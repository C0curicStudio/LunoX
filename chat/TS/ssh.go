package main

/*
#include <stdlib.h>
*/
import "C"

import (
	"bytes"
	"context"
	"encoding/json"
	"net"
	"strings"
	"sync"
	"time"

	"golang.org/x/crypto/ssh"
)

var (
	sshMu      sync.Mutex
	sshClients = map[string]*ssh.Client{}
)

type sshReply struct {
	Out  string `json:"out"`
	Err  string `json:"err"`
	Code int    `json:"code"`
	Fail string `json:"fail"`
}

func routesTailnet(host string) bool {
	h := strings.ToLower(host)
	if strings.HasSuffix(h, ".ts.net") {
		return true
	}
	if !strings.Contains(h, ".") && !strings.Contains(h, ":") && h != "localhost" {
		return true
	}
	if ip := net.ParseIP(h); ip != nil {
		if v4 := ip.To4(); v4 != nil {
			return v4[0] == 100 && v4[1] >= 64 && v4[1] <= 127
		}
	}
	return false
}

func dialAny(addr string) (net.Conn, error) {
	mu.Lock()
	s := srv
	mu.Unlock()
	host, _, _ := net.SplitHostPort(addr)
	if s != nil && routesTailnet(host) {
		ctx, cancel := context.WithTimeout(context.Background(), 12*time.Second)
		defer cancel()
		return s.Dial(ctx, "tcp", addr)
	}
	return net.DialTimeout("tcp", addr, 10*time.Second)
}

// 走 tailnet 时身份已由 WireGuard 验证；Tailscale SSH 用“无认证”即可，否则用私钥。
func sshConnect(addr, user, key string) (*ssh.Client, error) {
	var auth []ssh.AuthMethod
	if strings.TrimSpace(key) != "" {
		signer, err := ssh.ParsePrivateKey([]byte(key))
		if err != nil {
			return nil, err
		}
		auth = append(auth, ssh.PublicKeys(signer))
	}
	conn, err := dialAny(addr)
	if err != nil {
		return nil, err
	}
	cc, chans, reqs, err := ssh.NewClientConn(conn, addr, &ssh.ClientConfig{
		User:            user,
		Auth:            auth,
		HostKeyCallback: ssh.InsecureIgnoreHostKey(),
		Timeout:         15 * time.Second,
	})
	if err != nil {
		conn.Close()
		return nil, err
	}
	return ssh.NewClient(cc, chans, reqs), nil
}

func sshGet(addr, user, key string, fresh bool) (*ssh.Client, error) {
	k := addr + "|" + user
	sshMu.Lock()
	defer sshMu.Unlock()
	if c, ok := sshClients[k]; ok && !fresh {
		return c, nil
	}
	if c, ok := sshClients[k]; ok {
		c.Close()
		delete(sshClients, k)
	}
	c, err := sshConnect(addr, user, key)
	if err != nil {
		return nil, err
	}
	sshClients[k] = c
	return c, nil
}

func runOnce(c *ssh.Client, cmd, stdin string) (sshReply, error) {
	sess, err := c.NewSession()
	if err != nil {
		return sshReply{}, err
	}
	defer sess.Close()
	var out, errb bytes.Buffer
	sess.Stdout, sess.Stderr = &out, &errb
	sess.Stdin = strings.NewReader(stdin)
	done := make(chan error, 1)
	go func() { done <- sess.Run(cmd) }()
	select {
	case e := <-done:
		r := sshReply{Out: clip(out.String()), Err: clip(errb.String())}
		if e != nil {
			if x, ok := e.(*ssh.ExitError); ok {
				r.Code = x.ExitStatus()
				return r, nil
			}
			return r, e
		}
		return r, nil
	case <-time.After(40 * time.Second):
		sess.Close()
		return sshReply{}, context.DeadlineExceeded
	}
}

func clip(s string) string {
	if len(s) > 1<<20 {
		return s[:1<<20]
	}
	return s
}

//export LunoSSHExec
func LunoSSHExec(addr, user, key, cmd, stdin *C.char) *C.char {
	a, u, k, c, in := C.GoString(addr), C.GoString(user), C.GoString(key), C.GoString(cmd), C.GoString(stdin)
	reply := func(r sshReply) *C.char {
		b, _ := json.Marshal(r)
		return C.CString(string(b))
	}
	for attempt := 0; attempt < 2; attempt++ {
		cl, err := sshGet(a, u, k, attempt > 0)
		if err != nil {
			if attempt == 1 {
				return reply(sshReply{Fail: err.Error()})
			}
			continue
		}
		r, err := runOnce(cl, c, in)
		if err == nil {
			return reply(r)
		}
		if attempt == 1 {
			return reply(sshReply{Fail: err.Error()})
		}
	}
	return reply(sshReply{Fail: "连接失败"})
}
