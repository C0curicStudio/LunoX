//
//  ISHKernel.m
//  LunoChat
//
//  Trimmed from OpenMinis' ISHKernel.m (GPL-3.0): boot only, no host offloads,
//  no memory governors, no JIT crash handler (AOJIT is switched off).
//
#import "ISHKernel.h"
#import <UIKit/UIKit.h>
#include <sys/un.h>
#include <pthread.h>
#include <signal.h>
#include <unistd.h>
#include <stdlib.h>
#include <sys/select.h>
#include "ish/kernel/init.h"
#include "ish/kernel/task.h"
#include "ish/kernel/calls.h"
#include "ish/kernel/fs.h"
#include "ish/fs/fake.h"
#include "ish/fs/tty.h"
#include "ish/fs/dev.h"
#include "ish/fs/devices.h"
#include "ish/fs/path.h"
#include "ish/fs/fd.h"
#include "ish/emu/cpu.h"
#include "ish/kernel/mm.h"

// AOT runtime entry point (asbestos/guest-arm64/jit.h is not among the copied headers).
int jit_control(const char *cmd, size_t len);

NSNotificationName const ISHProcessExitedNotification = @"ISHProcessExited";
NSNotificationName const ISHTerminalOutputNotification = @"ISHTerminalOutput";

extern void (*exit_hook)(struct task *task, int code);
extern const char *sock_tmp_prefix;
extern void (*die_handler)(const char *msg);

static void luno_die_handler(const char *msg) {
    char buf[4096];
    int len = snprintf(buf, sizeof(buf), "\n=== iSH FATAL: %s ===\n", msg);
    write(STDERR_FILENO, buf, len);
    NSLog(@"ISHKernel: die() called: %s", msg);
    // Park the guest thread instead of taking down the whole app.
    sigset_t all;
    sigfillset(&all);
    pthread_sigmask(SIG_BLOCK, &all, NULL);
    select(0, NULL, NULL, NULL, NULL);
    __builtin_unreachable();
}

// Console TTY driver: the executor reads output through pipes, so console writes are dropped.
static int luno_tty_write(struct tty *tty, const void *buf, size_t len, bool blocking) { return (int)len; }
static int luno_tty_init(struct tty *tty) { return 0; }
static void luno_tty_cleanup(struct tty *tty) {}
static struct tty_driver_ops luno_console_ops = {
    .init = luno_tty_init,
    .write = luno_tty_write,
    .cleanup = luno_tty_cleanup,
};
DEFINE_TTY_DRIVER(luno_console_driver, &luno_console_ops, TTY_CONSOLE_MAJOR, 8);

static void luno_process_exit(struct task *task, int code) {
    // Only direct children of init; deeper descendants would contend on pids_lock.
    if (task->parent != NULL && task->parent->parent != NULL)
        return;
    pid_t pid = task->pid;
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:ISHProcessExitedNotification
                                                            object:nil
                                                          userInfo:@{@"pid": @(pid), @"code": @(code)}];
    });
}

@implementation ISHKernel {
    BOOL _isBooted;
}

+ (ISHKernel *)shared {
    static ISHKernel *instance = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ instance = [[ISHKernel alloc] init]; });
    return instance;
}

- (BOOL)isBooted { return _isBooted; }

- (int)bootWithRootPath:(NSString *)rootPath {
    if (_isBooted) return 0;
    int err;

    die_handler = luno_die_handler;

    NSString *dataPath = [rootPath stringByAppendingPathComponent:@"data"];
    err = mount_root(&fakefs, dataPath.fileSystemRepresentation);
    if (err < 0) { NSLog(@"ISHKernel: mount_root failed: %d", err); return err; }

    char canonical[PATH_MAX];
    if (realpath(dataPath.fileSystemRepresentation, canonical) != NULL) {
        fakefs_set_rootfs_data_path(canonical);
    }

    // AOT images are not linked into this app: keep the plain interpreter.
    jit_control("off", 3);

    err = become_first_process();
    if (err < 0) { NSLog(@"ISHKernel: become_first_process failed: %d", err); return err; }
    current->thread = pthread_self();

    generic_mkdirat(AT_PWD, "/dev", 0755);
    generic_mkdirat(AT_PWD, "/dev/pts", 0755);
    for (int i = 1; i <= 7; i++) {
        char path[16];
        snprintf(path, sizeof(path), "/dev/tty%d", i);
        generic_mknodat(AT_PWD, path, S_IFCHR|0666, dev_make(TTY_CONSOLE_MAJOR, i));
    }
    generic_mknodat(AT_PWD, "/dev/tty", S_IFCHR|0666, dev_make(TTY_ALTERNATE_MAJOR, DEV_TTY_MINOR));
    generic_mknodat(AT_PWD, "/dev/console", S_IFCHR|0666, dev_make(TTY_ALTERNATE_MAJOR, DEV_CONSOLE_MINOR));
    generic_mknodat(AT_PWD, "/dev/ptmx", S_IFCHR|0666, dev_make(TTY_ALTERNATE_MAJOR, DEV_PTMX_MINOR));
    generic_mknodat(AT_PWD, "/dev/null", S_IFCHR|0666, dev_make(MEM_MAJOR, DEV_NULL_MINOR));
    generic_mknodat(AT_PWD, "/dev/zero", S_IFCHR|0666, dev_make(MEM_MAJOR, DEV_ZERO_MINOR));
    generic_mknodat(AT_PWD, "/dev/full", S_IFCHR|0666, dev_make(MEM_MAJOR, DEV_FULL_MINOR));
    generic_mknodat(AT_PWD, "/dev/random", S_IFCHR|0666, dev_make(MEM_MAJOR, DEV_RANDOM_MINOR));
    generic_mknodat(AT_PWD, "/dev/urandom", S_IFCHR|0666, dev_make(MEM_MAJOR, DEV_URANDOM_MINOR));

    do_mount(&procfs, "proc", "/proc", "", 0);
    do_mount(&devptsfs, "devpts", "/dev/pts", "", 0);

    exit_hook = luno_process_exit;
    setenv("ISH_NETLINK_STUB", "1", 0);

    // Guest AF_UNIX sockets live in the app's tmp dir (sun_path is only 104 bytes on Darwin).
#if !TARGET_OS_SIMULATOR
    NSString *tmp = NSTemporaryDirectory();
    if ([tmp hasPrefix:@"/private/"]) tmp = [tmp substringFromIndex:strlen("/private")];
    NSString *prefix = [tmp stringByAppendingString:@"ishsock"];
    if (prefix.UTF8String && strlen(prefix.UTF8String) + 12 < sizeof(((struct sockaddr_un *)0)->sun_path)) {
        sock_tmp_prefix = strdup(prefix.UTF8String);
    }
#endif

    tty_drivers[TTY_CONSOLE_MAJOR] = &luno_console_driver;
    set_console_device(TTY_CONSOLE_MAJOR, 1);
    err = create_stdio("/dev/console", TTY_CONSOLE_MAJOR, 1);
    if (err < 0) NSLog(@"ISHKernel: create_stdio failed: %d (non-fatal)", err);

    _isBooted = YES;
    NSLog(@"ISHKernel: booted");
    return 0;
}

@end
