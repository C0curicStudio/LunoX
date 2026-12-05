// LunoX 内置 Tailscale：用 tsnet 在 App 进程内加入你的 tailnet（用户态网络，不需要 VPN 权限），
// 并在本机 127.0.0.1 开一个 SOCKS5 代理，云端 Agent 的请求从这里走进 tailnet。
package main

/*
#include <stdlib.h>
*/
import "C"

import (
	"context"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"strconv"
	"sync"
	"time"

	"tailscale.com/tsnet"
)

var (
	mu     sync.Mutex
	srv    *tsnet.Server
	ln     net.Listener
	lport  int
	lastEr string
)

type status struct {
	State   string   `json:"state"`   // off / starting / needsLogin / running / error
	AuthURL string   `json:"authURL"` // 需要登录时的网址
	IPs     []string `json:"ips"`
	Name    string   `json:"name"`
	Port    int      `json:"port"` // 本机 SOCKS5 端口
	Error   string   `json:"error"`
}

func cstr(s string) *C.char { return C.CString(s) }

//export LunoTSStart
func LunoTSStart(stateDir, hostname, authKey *C.char) *C.char {
	mu.Lock()
	defer mu.Unlock()
	if srv != nil {
		return cstr("")
	}
	s := &tsnet.Server{
		Dir:      C.GoString(stateDir),
		Hostname: C.GoString(hostname),
		AuthKey:  C.GoString(authKey),
		Logf:     func(string, ...any) {},
	}
	if err := s.Start(); err != nil {
		lastEr = err.Error()
		return cstr(lastEr)
	}
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		s.Close()
		lastEr = err.Error()
		return cstr(lastEr)
	}
	srv, ln, lport, lastEr = s, l, l.Addr().(*net.TCPAddr).Port, ""
	go serve(s, l)
	return cstr("")
}

//export LunoTSStatus
func LunoTSStatus() *C.char {
	mu.Lock()
	s, p, e := srv, lport, lastEr
	mu.Unlock()
	st := status{State: "off", Port: p, Error: e}
	if e != "" {
		st.State = "error"
	}
	if s != nil {
		st.State = "starting"
		ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
		defer cancel()
		if lc, err := s.LocalClient(); err == nil {
			if r, err := lc.Status(ctx); err == nil {
				st.AuthURL = r.AuthURL
				switch r.BackendState {
				case "Running":
					st.State = "running"
				case "NeedsLogin":
					st.State = "needsLogin"
				}
				if r.Self != nil {
					st.Name = r.Self.HostName
				}
				for _, ip := range r.TailscaleIPs {
					st.IPs = append(st.IPs, ip.String())
				}
			}
		}
	}
	b, _ := json.Marshal(st)
	return cstr(string(b))
}

//export LunoTSStop
func LunoTSStop() {
	mu.Lock()
	defer mu.Unlock()
	if ln != nil {
		ln.Close()
	}
	if srv != nil {
		srv.Close()
	}
	srv, ln, lport = nil, nil, 0
}

//export LunoTSLogout
func LunoTSLogout() {
	mu.Lock()
	s := srv
	mu.Unlock()
	if s != nil {
		if lc, err := s.LocalClient(); err == nil {
			ctx, cancel := context.WithTimeout(context.Background(), 8*time.Second)
			defer cancel()
			lc.Logout(ctx)
		}
	}
	LunoTSStop()
}

// LunoTSForward 在本机开一个端口，把连接转到 tailnet 里的 host:port（给 VNC 这类原始 TCP 用）。
// 返回端口号字符串；失败时以 "!" 开头。
//
//export LunoTSForward
func LunoTSForward(addr *C.char) *C.char {
	mu.Lock()
	s := srv
	mu.Unlock()
	if s == nil {
		return cstr("!Tailscale 未连接")
	}
	target := C.GoString(addr)
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		return cstr("!" + err.Error())
	}
	go func() {
		defer l.Close()
		l.(*net.TCPListener).SetDeadline(time.Now().Add(20 * time.Second))
		c, err := l.Accept()
		if err != nil {
			return
		}
		defer c.Close()
		ctx, cancel := context.WithTimeout(context.Background(), 12*time.Second)
		defer cancel()
		up, err := s.Dial(ctx, "tcp", target)
		if err != nil {
			return
		}
		defer up.Close()
		done := make(chan struct{}, 2)
		go func() { io.Copy(up, c); done <- struct{}{} }()
		go func() { io.Copy(c, up); done <- struct{}{} }()
		<-done
	}()
	return cstr(strconv.Itoa(l.Addr().(*net.TCPAddr).Port))
}

//export LunoTSFree
func LunoTSFree(p *C.char) { C.free(unsafe_(p)) }

func serve(s *tsnet.Server, l net.Listener) {
	for {
		c, err := l.Accept()
		if err != nil {
			return
		}
		go handle(s, c)
	}
}

// 最小 SOCKS5（无认证、只支持 CONNECT）
func handle(s *tsnet.Server, c net.Conn) {
	defer c.Close()
	c.SetDeadline(time.Now().Add(15 * time.Second))
	h := make([]byte, 2)
	if _, err := io.ReadFull(c, h); err != nil || h[0] != 5 {
		return
	}
	if _, err := io.CopyN(io.Discard, c, int64(h[1])); err != nil {
		return
	}
	c.Write([]byte{5, 0})
	r := make([]byte, 4)
	if _, err := io.ReadFull(c, r); err != nil || r[1] != 1 {
		c.Write([]byte{5, 7, 0, 1, 0, 0, 0, 0, 0, 0})
		return
	}
	var host string
	switch r[3] {
	case 1:
		b := make([]byte, 4)
		if _, err := io.ReadFull(c, b); err != nil {
			return
		}
		host = net.IP(b).String()
	case 4:
		b := make([]byte, 16)
		if _, err := io.ReadFull(c, b); err != nil {
			return
		}
		host = net.IP(b).String()
	case 3:
		n := make([]byte, 1)
		if _, err := io.ReadFull(c, n); err != nil {
			return
		}
		b := make([]byte, n[0])
		if _, err := io.ReadFull(c, b); err != nil {
			return
		}
		host = string(b)
	default:
		return
	}
	pb := make([]byte, 2)
	if _, err := io.ReadFull(c, pb); err != nil {
		return
	}
	addr := net.JoinHostPort(host, strconv.Itoa(int(binary.BigEndian.Uint16(pb))))
	ctx, cancel := context.WithTimeout(context.Background(), 12*time.Second)
	defer cancel()
	up, err := s.Dial(ctx, "tcp", addr)
	if err != nil {
		c.Write([]byte{5, 4, 0, 1, 0, 0, 0, 0, 0, 0})
		return
	}
	defer up.Close()
	c.Write([]byte{5, 0, 0, 1, 0, 0, 0, 0, 0, 0})
	c.SetDeadline(time.Time{})
	done := make(chan struct{}, 2)
	go func() { io.Copy(up, c); done <- struct{}{} }()
	go func() { io.Copy(c, up); done <- struct{}{} }()
	<-done
}

var _ = errors.New
var _ = fmt.Sprint

func main() {}
