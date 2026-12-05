#ifndef LUNO_TS_H
#define LUNO_TS_H
// 内置 Tailscale（Go tsnet 编译成静态库）。返回的字符串用 LunoTSFree 释放。
char *LunoTSStart(char *stateDir, char *hostname, char *authKey);
char *LunoTSStatus(void);
void LunoTSStop(void);
void LunoTSKick(void);
void LunoTSLogout(void);
char *LunoTSForward(char *addr);
char *LunoSSHExec(char *addr, char *user, char *key, char *cmd, char *stdin);
void LunoTSFree(char *p);
#endif
