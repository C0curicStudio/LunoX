//
//  ISHKernel.h
//  LunoChat
//
//  Minimal embedded iSH (ARM64) kernel boot, derived from OpenMinis' ISHKernel.
//  GPL-3.0 (see LICENSE-SANDBOX.md).
//
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

extern NSNotificationName const ISHProcessExitedNotification;
extern NSNotificationName const ISHTerminalOutputNotification;

@interface ISHKernel : NSObject
@property (class, readonly) ISHKernel *shared;
@property (nonatomic, readonly) BOOL isBooted;
/// Mount the fakefs root at `rootPath` (contains data/ and meta.db) and start init.
/// @return 0 on success, negative error code otherwise.
- (int)bootWithRootPath:(NSString *)rootPath;
@end

NS_ASSUME_NONNULL_END
