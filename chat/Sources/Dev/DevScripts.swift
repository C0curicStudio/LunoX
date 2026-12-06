import Foundation

/// 在 claude-dev 服务器上用 python3 执行的脚本（通过 SSH 的 stdin 送过去，不落地、不放进命令行）。
/// 记忆服务只绑 127.0.0.1，所以所有记忆请求都在服务器本机发出，Bearer 密钥由服务器自己读取，客户端不保存。
enum DevScripts {
    static let launcher = "python3 -c 'import sys;s=sys.stdin.read();h,p=s.split(\"\\n#PAYLOAD\\n\",1);exec(h)'"

    static let source = #"""
import json, os, re, shlex, subprocess, time, shutil, urllib.request, urllib.error

P = json.loads(p)
HOME = os.path.expanduser("~")

def sh(cmd, inp=None, timeout=20):
    r = subprocess.run(cmd, shell=True, capture_output=True, text=True, input=inp, timeout=timeout)
    return r.stdout.strip()

def read_json(path):
    try:
        with open(path) as f:
            return json.load(f)
    except Exception:
        return {}

def backup(path):
    if os.path.exists(path):
        shutil.copy2(path, path + ".bak-" + time.strftime("%Y%m%d-%H%M%S"))

def write_json(path, data):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    backup(path)
    text = json.dumps(data, ensure_ascii=False, indent=2)
    json.loads(text)
    tmp = path + ".tmp"
    with open(tmp, "w") as f:
        f.write(text + "\n")
    os.chmod(tmp, 0o600)
    os.replace(tmp, path)

def am_secret():
    if os.environ.get("AGENTMEMORY_SECRET"):
        return os.environ["AGENTMEMORY_SECRET"]
    for path in (HOME + "/.agentmemory/secret", HOME + "/.agentmemory/.env"):
        try:
            t = open(path).read().strip()
        except Exception:
            continue
        m = re.search(r"AGENTMEMORY_SECRET=(\S+)", t)
        if m:
            return m.group(1).strip("'\"")
        if "=" not in t and t:
            return t
    return ""

def am(method, path, body=None):
    url = "http://127.0.0.1:" + str(P.get("port", 3111)) + path
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, method=method)
    req.add_header("Content-Type", "application/json")
    sec = am_secret()
    if sec:
        req.add_header("Authorization", "Bearer " + sec)
    try:
        with urllib.request.urlopen(req, timeout=25) as r:
            raw = r.read().decode()
            return r.status, (json.loads(raw) if raw else {})
    except urllib.error.HTTPError as e:
        raw = e.read().decode()
        try:
            return e.code, json.loads(raw)
        except Exception:
            return e.code, {"error": raw[:200]}
    except Exception as e:
        return 0, {"error": str(e)}

op = P["op"]
out = {}

if op == "status":
    settings = read_json(HOME + "/.claude/settings.json")
    env = settings.get("env", {})
    out["claude"] = {"base": env.get("ANTHROPIC_BASE_URL", ""), "model": env.get("ANTHROPIC_MODEL", ""),
                     "api": bool(env.get("ANTHROPIC_AUTH_TOKEN")), "cleanup": settings.get("cleanupPeriodDays")}
    out["mode"] = sh("cat ~/work/.agent_mode 2>/dev/null")
    out["tmux"] = sh("tmux ls -F '#{session_name}' 2>/dev/null").split()
    out["claudeVersion"] = sh("claude --version 2>&1 | head -1")
    out["hermesVersion"] = sh("hermes --version 2>&1 | head -1")
    out["files"] = {n: os.path.exists(HOME + "/work/" + n) for n in ("AGENTS.md", "PROGRESS.md")}
    hit = sh("grep -rIl agentmemory ~/.claude/settings.json ~/.claude.json ~/.claude/plugins ~/.hermes/config.yaml ~/.hermes/plugins 2>/dev/null | head -20")
    out["amClaude"] = any(("/.claude" in x) for x in hit.split("\n") if x)
    out["amHermes"] = any(("/.hermes" in x) for x in hit.split("\n") if x)

elif op == "claude_env":
    path = HOME + "/.claude/settings.json"
    settings = read_json(path)
    env = settings.setdefault("env", {})
    keys = ["ANTHROPIC_BASE_URL", "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_MODEL", "ANTHROPIC_DEFAULT_OPUS_MODEL",
            "ANTHROPIC_DEFAULT_SONNET_MODEL", "ANTHROPIC_DEFAULT_HAIKU_MODEL"]
    for k in keys:
        env.pop(k, None)
    if not P.get("clear"):
        env["ANTHROPIC_BASE_URL"] = P["base"]
        env["ANTHROPIC_AUTH_TOKEN"] = P["token"]
        env["ANTHROPIC_MODEL"] = P["model"]
        if P.get("allTiers"):
            env["ANTHROPIC_DEFAULT_OPUS_MODEL"] = P["model"]
            env["ANTHROPIC_DEFAULT_SONNET_MODEL"] = P["model"]
            env["ANTHROPIC_DEFAULT_HAIKU_MODEL"] = P["model"]
    if not env:
        settings.pop("env", None)
    write_json(path, settings)
    out["ok"] = True

elif op == "cleanup":
    path = HOME + "/.claude/settings.json"
    settings = read_json(path)
    cur = settings.get("cleanupPeriodDays", 30)
    new = int(P["days"])
    if new < int(cur):
        out["error"] = "不能改小：会让旧会话无法 resume（当前 %s 天）" % cur
    else:
        settings["cleanupPeriodDays"] = new
        write_json(path, settings)
        out["ok"] = True

elif op == "hermes_set":
    cfg = HOME + "/.hermes/config.yaml"
    backup(cfg)
    res = []
    for k, v in (("model.provider", "custom"), ("model.base_url", P["base"]), ("model.default", P["model"])):
        r = subprocess.run(["hermes", "config", "set", k, v], capture_output=True, text=True, timeout=30)
        res.append(r.returncode)
    envp = HOME + "/.hermes/.env"
    backup(envp)
    lines = []
    try:
        lines = open(envp).read().splitlines()
    except Exception:
        pass
    lines = [l for l in lines if not l.startswith("OPENAI_API_KEY=")]
    lines.append("OPENAI_API_KEY=" + P["token"])
    os.makedirs(os.path.dirname(envp), exist_ok=True)
    with open(envp, "w") as f:
        f.write("\n".join(lines) + "\n")
    os.chmod(envp, 0o600)
    out["codes"] = res
    out["ok"] = all(c == 0 for c in res)

elif op == "sessions":
    base = HOME + "/.claude/projects"
    items = []
    for d in os.listdir(base) if os.path.isdir(base) else []:
        dp = os.path.join(base, d)
        for fn in os.listdir(dp) if os.path.isdir(dp) else []:
            if fn.endswith(".jsonl"):
                fp = os.path.join(dp, fn)
                items.append((os.path.getmtime(fp), fp, d, fn[:-6]))
    items.sort(reverse=True)
    res = []
    for mt, fp, d, sid in items[:int(P.get("limit", 30))]:
        cwd, title = "", ""
        try:
            with open(fp) as f:
                for i, line in enumerate(f):
                    if i > 400:
                        break
                    try:
                        o = json.loads(line)
                    except Exception:
                        continue
                    if not cwd and o.get("cwd"):
                        cwd = o["cwd"]
                    if not title and o.get("type") == "user":
                        c = (o.get("message") or {}).get("content")
                        if isinstance(c, list):
                            c = " ".join(x.get("text", "") for x in c if isinstance(x, dict))
                        if isinstance(c, str) and c.strip() and not c.startswith("<"):
                            title = c.strip().replace("\n", " ")[:60]
                    if cwd and title:
                        break
        except Exception:
            pass
        res.append({"id": sid, "cwd": cwd, "dir": d, "mtime": int(mt), "title": title})
    out["sessions"] = res

elif op == "tmux_start":
    name, cmd, cwd = P["session"], P["cmd"], P.get("cwd") or (HOME + "/work")
    os.makedirs(cwd, exist_ok=True)
    exists = subprocess.run(["tmux", "has-session", "-t", name], capture_output=True).returncode == 0
    if exists and P.get("restart"):
        subprocess.run(["tmux", "respawn-pane", "-k", "-t", name, "-c", cwd, cmd], capture_output=True)
    elif not exists:
        subprocess.run(["tmux", "new-session", "-d", "-s", name, "-c", cwd, "-x", "110", "-y", "40", cmd], capture_output=True)
    out["ok"] = subprocess.run(["tmux", "has-session", "-t", name], capture_output=True).returncode == 0
    if P.get("mode"):
        os.makedirs(HOME + "/work", exist_ok=True)
        open(HOME + "/work/.agent_mode", "w").write(P["mode"])

elif op == "capture":
    r = subprocess.run(["tmux", "capture-pane", "-p", "-J", "-t", P["session"], "-S", "-" + str(P.get("lines", 120))],
                       capture_output=True, text=True)
    out["alive"] = r.returncode == 0
    out["text"] = r.stdout.rstrip()

elif op == "send":
    if P.get("text"):
        subprocess.run(["tmux", "send-keys", "-t", P["session"], "-l", "--", P["text"]], capture_output=True)
        time.sleep(0.15)
    for k in P.get("keys", []):
        subprocess.run(["tmux", "send-keys", "-t", P["session"], k], capture_output=True)
    out["ok"] = True

elif op == "am_health":
    code, body = am("GET", "/agentmemory/health")
    out["code"], out["body"] = code, body
    c2, b2 = am("GET", "/agentmemory/memories?count=true&latest=true&agentId=*")
    out["counts"] = b2 if c2 == 200 else {}

elif op == "am_list":
    q = "/agentmemory/memories?latest=true&agentId=*&includeOrphans=true&limit=%d" % int(P.get("limit", 200))
    if P.get("q"):
        q += "&q=" + urllib.request.quote(P["q"])
    if P.get("project"):
        q += "&project=" + urllib.request.quote(P["project"])
    code, body = am("GET", q)
    mems = []
    for m in body.get("memories", []) if code == 200 else []:
        mems.append({"id": m.get("id"), "title": m.get("title", ""), "type": m.get("type", ""),
                     "snippet": (m.get("content") or "")[:240], "project": m.get("project", ""),
                     "agent": m.get("agentId", ""), "channel": (m.get("origin") or {}).get("channel", ""),
                     "created": m.get("createdAt", ""), "forgetAfter": m.get("forgetAfter", "")})
    out["code"], out["memories"], out["total"] = code, mems, body.get("total", len(mems)) if code == 200 else 0
    if code != 200:
        out["error"] = body.get("error", "HTTP %s" % code)

elif op == "am_get":
    code, body = am("GET", "/agentmemory/memories/" + P["id"])
    m = body.get("memory", {}) if code == 200 else {}
    out["code"], out["memory"] = code, m

elif op == "am_remember":
    body = {"content": P["content"], "type": P.get("type", "fact")}
    for k in ("project", "agentId", "concepts", "files"):
        if P.get(k):
            body[k] = P[k]
    if P.get("ttlDays"):
        body["ttlDays"] = P["ttlDays"]
    code, resp = am("POST", "/agentmemory/remember", body)
    out["code"] = code
    out["ok"] = code in (200, 201)
    if not out["ok"]:
        out["error"] = resp.get("error", "HTTP %s" % code)

elif op == "am_permanent":
    code, body = am("GET", "/agentmemory/memories/" + P["id"])
    m = body.get("memory", {}) if code == 200 else {}
    if not m:
        out["ok"], out["error"] = False, "找不到这条记忆"
    else:
        b = {"content": m.get("content", ""), "type": m.get("type", "fact")}
        for k in ("project", "concepts", "files", "agentId"):
            if m.get(k):
                b[k] = m[k]
        c, resp = am("POST", "/agentmemory/remember", b)
        out["ok"] = c in (200, 201)
        if not out["ok"]:
            out["error"] = resp.get("error", "HTTP %s" % c)

elif op == "am_delete":
    code, resp = am("DELETE", "/agentmemory/governance/memories", {"memoryIds": P["ids"], "reason": "client"})
    out["code"], out["ok"] = code, code == 200
    if code != 200:
        out["error"] = resp.get("error", "HTTP %s" % code)

elif op == "am_bulk":
    code, resp = am("POST", "/agentmemory/governance/bulk-delete", {"project": P["project"], "dryRun": bool(P.get("dryRun"))})
    out["code"], out["resp"] = code, resp

elif op == "am_sweep":
    code, resp = am("POST", "/agentmemory/auto-forget", {"dryRun": bool(P.get("dryRun"))})
    out["code"], out["resp"] = code, resp

elif op == "am_ttl_all":
    code, body = am("GET", "/agentmemory/memories?latest=true&agentId=*&includeOrphans=true&limit=1000")
    n = 0
    for m in body.get("memories", []) if code == 200 else []:
        if m.get("forgetAfter"):
            continue
        b = {"content": m.get("content", ""), "type": m.get("type", "fact"), "ttlDays": P["ttlDays"]}
        for k in ("project", "concepts", "files"):
            if m.get(k):
                b[k] = m[k]
        if m.get("agentId"):
            b["agentId"] = m["agentId"]
        c, _ = am("POST", "/agentmemory/remember", b)
        if c in (200, 201):
            n += 1
    out["code"], out["updated"] = code, n

elif op == "cc_run":
    d = HOME + "/.luno/run"
    os.makedirs(d, exist_ok=True)
    rid = P["rid"]
    cwd = P.get("cwd") or (HOME + "/work")
    os.makedirs(cwd, exist_ok=True)
    with open(d + "/" + rid + ".in", "w") as f:
        f.write(P["prompt"])
    args = "claude -p --output-format stream-json --verbose --permission-mode " + shlex.quote(P.get("perm", "acceptEdits"))
    envs = "".join("export %s=%s; " % (k, shlex.quote(str(v))) for k, v in (P.get("env") or {}).items() if re.match(r"^[A-Za-z_][A-Za-z0-9_]*$", k))
    if P.get("system"):
        with open(d + "/" + rid + ".sys", "w") as f:
            f.write(P["system"])
        args += ' --append-system-prompt "$(cat ' + shlex.quote(d + "/" + rid + ".sys") + ')"'
    if P.get("session"):
        args += " --resume " + shlex.quote(P["session"])
        if P.get("fork"):
            args += " --fork-session"
    args = envs + args
    sh_cmd = "cd %s && %s < %s.in > %s.out 2> %s.err; echo $? > %s.done" % (shlex.quote(cwd), args, shlex.quote(d + "/" + rid), shlex.quote(d + "/" + rid), shlex.quote(d + "/" + rid), shlex.quote(d + "/" + rid))
    proc = subprocess.Popen(["sh", "-c", sh_cmd], start_new_session=True, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    open(d + "/" + rid + ".pid", "w").write(str(proc.pid))
    out["ok"] = True

elif op == "cc_poll":
    d = HOME + "/.luno/run/" + P["rid"]
    off = int(P.get("offset", 0))
    chunk = b""
    try:
        with open(d + ".out", "rb") as f:
            f.seek(off)
            chunk = f.read()
    except Exception:
        pass
    cut = chunk.rfind(b"\n") + 1
    done = os.path.exists(d + ".done")
    if done and cut < len(chunk):
        cut = len(chunk)
    out["text"] = chunk[:cut].decode("utf-8", "ignore")
    out["offset"] = off + cut
    out["done"] = done and (off + cut) >= (os.path.getsize(d + ".out") if os.path.exists(d + ".out") else 0)
    if out["done"]:
        try:
            out["code"] = int(open(d + ".done").read().strip() or 0)
        except Exception:
            out["code"] = 0
        try:
            out["err"] = open(d + ".err").read()[-400:]
        except Exception:
            out["err"] = ""

elif op == "mcp_sync":
    # 把连接器同步给云端的 Claude Code（claude mcp add，用户级）。令牌只经 SSH 送达，不写日志。
    res = []
    for s in P.get("servers", []):
        n = re.sub(r"[^A-Za-z0-9_-]", "-", s.get("name", "") or "mcp")[:40]
        sh("claude mcp remove -s user " + shlex.quote(n) + " 2>&1")
        cmd = "claude mcp add -s user --transport http " + shlex.quote(n) + " " + shlex.quote(s["url"])
        for h in s.get("headers", []):
            cmd += " --header " + shlex.quote(h)
        r = subprocess.run(cmd + " 2>&1", shell=True, capture_output=True, text=True, timeout=30)
        res.append({"name": n, "ok": r.returncode == 0, "err": (r.stdout or "")[-120:] if r.returncode else ""})
    out["results"] = res

elif op == "cc_usage":
    # Claude 订阅用量：读服务器上已登录的 Claude Code 凭据，请求 Anthropic 的 usage 接口；令牌只在服务器上用，不回传
    cred = read_json(HOME + "/.claude/.credentials.json").get("claudeAiOauth", {})
    tok = cred.get("accessToken", "")
    if not tok:
        out["error"] = "服务器上的 Claude Code 没有登录订阅账号"
    else:
        req = urllib.request.Request("https://api.anthropic.com/api/oauth/usage", headers={
            "Authorization": "Bearer " + tok, "anthropic-beta": "oauth-2025-04-20",
            "Accept": "application/json", "User-Agent": "claude-cli/2.0"})
        try:
            with urllib.request.urlopen(req, timeout=15) as r:
                out["usage"] = json.loads(r.read().decode())
            out["plan"] = cred.get("subscriptionType", "")
        except urllib.error.HTTPError as e:
            out["error"] = "用量接口返回 HTTP %s" % e.code
        except Exception as e:
            out["error"] = str(e)[:120]

elif op == "gh_api":
    hd = {"Accept": "application/vnd.github+json", "User-Agent": "luno", "X-GitHub-Api-Version": "2022-11-28"}
    if P.get("token"):
        hd["Authorization"] = "Bearer " + P["token"]
    try:
        with urllib.request.urlopen(urllib.request.Request("https://api.github.com" + P["path"], headers=hd), timeout=20) as r:
            out["body"] = r.read().decode()
    except urllib.error.HTTPError as e:
        out["error"] = "GitHub 返回 HTTP %s%s" % (e.code, "（令牌无效或没有权限）" if e.code in (401, 403) else "")
    except Exception as e:
        out["error"] = str(e)[:120]

elif op == "repo_prepare":
    import base64, hashlib
    repo, branch, tok = P.get("repo", ""), P.get("branch") or "", P.get("token") or ""
    if not re.match(r"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$", repo) or (branch and not re.match(r"^[A-Za-z0-9_./-]+$", branch)):
        out["error"] = "仓库或分支名不合法"
    else:
        dirn = HOME + "/work/" + repo.replace("/", "__")
        hdr = ""
        if tok:
            hdr = "-c http.extraHeader=" + shlex.quote("Authorization: Basic " + base64.b64encode(("x-access-token:" + tok).encode()).decode())
        os.makedirs(HOME + "/work", exist_ok=True)
        if not os.path.isdir(dirn + "/.git"):
            r = subprocess.run("git %s clone %s %s" % (hdr, shlex.quote("https://github.com/" + repo + ".git"), shlex.quote(dirn)), shell=True, capture_output=True, text=True, timeout=240)
            if r.returncode != 0:
                out["error"] = "克隆失败：" + (r.stderr or "")[-200:]
        if "error" not in out:
            if branch:
                bq = shlex.quote(branch)
                subprocess.run("cd %s && git %s fetch --all --prune && (git checkout %s || git checkout -b %s origin/%s) && (git %s pull --ff-only || true)" % (shlex.quote(dirn), hdr, bq, bq, bq, hdr), shell=True, capture_output=True, text=True, timeout=120)
            else:
                subprocess.run("cd %s && git %s pull --ff-only || true" % (shlex.quote(dirn), hdr), shell=True, capture_output=True, text=True, timeout=120)
            out["cwd"] = dirn
            script = P.get("script") or ""
            if script.strip():
                mk = dirn + "/.git/luno_setup_" + hashlib.md5(script.encode()).hexdigest()[:10]
                if not os.path.exists(mk):
                    open(mk, "w").write("1")
                    envv = dict(os.environ)
                    for k, v in (P.get("vars") or {}).items():
                        if re.match(r"^[A-Za-z_][A-Za-z0-9_]*$", k):
                            envv[k] = str(v)
                    os.makedirs(HOME + "/.luno", exist_ok=True)
                    lg = open(HOME + "/.luno/setup.log", "a")
                    subprocess.Popen(["bash", "-c", script], cwd=dirn, env=envv, stdout=lg, stderr=lg, stdin=subprocess.DEVNULL, start_new_session=True)
                    out["note"] = "设置脚本已在后台运行"

elif op == "skills_sync":
    # 本地安装的技能同步到云端：Claude Code（~/.claude/skills）和 Hermes（~/.hermes/skills）共用同一份 SKILL.md
    import hashlib
    man_path = HOME + "/.luno/skills.json"
    old = read_json(man_path).get("slugs", [])
    keep = []
    for s in P.get("skills", []):
        nm = s.get("name", "") or "skill"
        ascii_part = re.sub(r"[^a-z0-9]+", "-", nm.lower()).strip("-")[:32]
        slug = "lx-" + (ascii_part or hashlib.md5(nm.encode()).hexdigest()[:8])
        desc = re.sub(r"\s+", " ", (nm + "：" + (s.get("summary", "") or nm))).strip()[:300]
        body = "---\nname: " + slug + "\ndescription: " + desc.replace(":", "：") + "\n---\n\n" + (s.get("content", "") or "")
        for root in (HOME + "/.claude/skills", HOME + "/.hermes/skills"):
            dd = root + "/" + slug
            os.makedirs(dd, exist_ok=True)
            with open(dd + "/SKILL.md", "w") as f:
                f.write(body)
            for fn, txt in (s.get("files", {}) or {}).items():
                safe = os.path.basename(fn)
                if safe and safe != "SKILL.md":
                    with open(dd + "/" + safe, "w") as f:
                        f.write(txt)
        keep.append(slug)
    for slug in old:
        if slug not in keep:
            for root in (HOME + "/.claude/skills", HOME + "/.hermes/skills"):
                shutil.rmtree(root + "/" + slug, ignore_errors=True)
    os.makedirs(os.path.dirname(man_path), exist_ok=True)
    with open(man_path, "w") as f:
        json.dump({"slugs": keep}, f)
    out["count"] = len(keep)

elif op in ("cc_cron_list", "cc_cron_set", "cc_cron_act"):
    # 云端 Claude Code 的定时任务：写在服务器的 crontab 里（标记 # lunox:<id>|<名称>|<模型>），提示词放 ~/.luno/cron/<id>.prompt
    cd = HOME + "/.luno/cron"
    os.makedirs(cd, exist_ok=True)
    cur = subprocess.run("crontab -l 2>/dev/null", shell=True, capture_output=True, text=True).stdout
    lines = cur.split("\n")
    pat = re.compile(r"^(#PAUSED# )?(\S+ \S+ \S+ \S+ \S+) .*# lunox:([0-9a-z]+)\|([^|]*)\|(.*)$")

    def save(ls):
        body = "\n".join(ls).strip("\n") + "\n"
        subprocess.run("crontab -", shell=True, input=body, text=True)

    def find(i):
        for n, l in enumerate(lines):
            m = pat.match(l)
            if m and m.group(3) == i:
                return n, m
        return None, None

    def mk(i, name, sched, model, on):
        script = cd + "/" + i + ".sh"
        cmd = "claude -p --permission-mode acceptEdits" + ((" --model " + shlex.quote(model)) if model else "") + ' "$(cat ' + shlex.quote(cd + "/" + i + ".prompt") + ')"'
        with open(script, "w") as f:
            f.write("#!/bin/sh\nexport PATH=$HOME/.local/bin:$HOME/.npm-global/bin:/usr/local/bin:$PATH\ncd ~/work 2>/dev/null || cd ~\n" + cmd + "\n")
        os.chmod(script, 0o755)
        line = "%s sh %s >> %s 2>&1 # lunox:%s|%s|%s" % (sched, shlex.quote(script), shlex.quote(cd + "/" + i + ".log"), i, name, model)
        return line if on else "#PAUSED# " + line

    if op == "cc_cron_list":
        jobs = []
        for l in lines:
            m = pat.match(l)
            if m:
                i = m.group(3)
                try:
                    pr = open(cd + "/" + i + ".prompt").read()
                except Exception:
                    pr = ""
                jobs.append({"id": i, "name": m.group(4), "schedule": m.group(2), "enabled": not m.group(1), "model": m.group(5), "prompt": pr})
        out["jobs"] = jobs
    elif op == "cc_cron_set":
        i = P.get("id") or str(int(time.time() * 1000))[-8:]
        name = re.sub(r"[|\n#]", " ", P.get("name", "") or "任务")[:40]
        model = re.sub(r"[^A-Za-z0-9_.\-:/\[\]]", "", P.get("model", "") or "")
        with open(cd + "/" + i + ".prompt", "w") as f:
            f.write(P.get("prompt", ""))
        n, m = find(i)
        on = P.get("enabled", False) if m is None else (not m.group(1))
        line = mk(i, name, P["schedule"], model, on)
        if n is None:
            lines.append(line)
        else:
            lines[n] = line
        save(lines)
        out["id"] = i
    else:
        i = P["id"]
        act = P["action"]
        n, m = find(i)
        if m is None:
            out["error"] = "找不到这个任务"
        elif act == "remove":
            del lines[n]
            save(lines)
            for ext in (".sh", ".prompt", ".log"):
                try:
                    os.remove(cd + "/" + i + ext)
                except Exception:
                    pass
        elif act in ("pause", "resume"):
            lines[n] = mk(i, m.group(4), m.group(2), m.group(5), act == "resume")
            save(lines)
        elif act == "run":
            subprocess.Popen(["sh", cd + "/" + i + ".sh"], start_new_session=True, stdin=subprocess.DEVNULL,
                             stdout=open(cd + "/" + i + ".log", "a"), stderr=subprocess.STDOUT)
        out["ok"] = "error" not in out

elif op == "cc_stop":
    import signal
    try:
        pid = int(open(HOME + "/.luno/run/" + P["rid"] + ".pid").read())
        os.killpg(pid, signal.SIGTERM)
    except Exception:
        pass
    out["ok"] = True

elif op == "watch_install":
    d = HOME + "/.luno"
    os.makedirs(d, exist_ok=True)
    with open(d + "/watch.py", "w") as f:
        f.write(P["script"])
    cfgp = d + "/watch.json"
    with open(cfgp, "w") as f:
        json.dump({"kind": P.get("kind", ""), "url": P.get("url", "")}, f)
    os.chmod(cfgp, 0o600)
    subprocess.run(["tmux", "kill-session", "-t", "lunowatch"], capture_output=True)
    r = subprocess.run(["tmux", "new-session", "-d", "-s", "lunowatch", "python3 " + d + "/watch.py"], capture_output=True)
    out["ok"] = r.returncode == 0
    if not out["ok"]:
        out["error"] = "启动 tmux 失败（服务器装了 tmux 吗）"

elif op == "watch_stop":
    subprocess.run(["tmux", "kill-session", "-t", "lunowatch"], capture_output=True)
    out["ok"] = True

elif op == "events":
    fp = HOME + "/.luno/events.jsonl"
    size = os.path.getsize(fp) if os.path.exists(fp) else 0
    since = int(P.get("since", -1))
    evs = []
    if since >= 0 and size > since:
        with open(fp, "rb") as f:
            f.seek(since)
            for line in f.read().decode(errors="ignore").splitlines():
                try:
                    evs.append(json.loads(line))
                except Exception:
                    pass
    out["events"], out["offset"] = evs[-20:], size
    out["running"] = subprocess.run(["tmux", "has-session", "-t", "lunowatch"], capture_output=True).returncode == 0

print(json.dumps(out, ensure_ascii=False))
"""#

    /// 服务器上常驻的观察者：盯着 tmux 里的 cc / hermes，发现“完成 / 等待确认 / 额度用尽”就记录并（可选）推送。
    /// 判断靠画面文字匹配，是经验规则，Claude Code / Hermes 改了提示语就要调整。
    static let watcher = #"""
import json, os, re, subprocess, time, urllib.parse, urllib.request

H = os.path.expanduser("~")
D = H + "/.luno"
os.makedirs(D, exist_ok=True)
SESS = ["cc", "hermes"]
NAME = {"cc": "Claude Code", "hermes": "Hermes"}
QUOTA = re.compile(r"(usage limit reached|5-hour limit reached|limit reached|hit your (usage )?limit|quota exceeded|insufficient_quota|credit balance is too low|rate limit exceeded)", re.I)
PERM = re.compile(r"(do you want to (proceed|make this edit|create|run|allow)|\(y/n\)|\[y/n\]|allow this|approve this|permission to)", re.I)
BUSY = re.compile(r"esc to interrupt", re.I)

def cfg():
    try:
        return json.load(open(D + "/watch.json"))
    except Exception:
        return {}

def push(title, msg):
    c = cfg()
    kind, url = c.get("kind", ""), c.get("url", "")
    if not kind or not url:
        return
    try:
        if kind == "ntfy":
            req = urllib.request.Request(url, data=msg.encode(), method="POST")
            req.add_header("Title", "LunoX")
            urllib.request.urlopen(req, timeout=10)
        elif kind == "bark":
            u = url.rstrip("/") + "/" + urllib.parse.quote(title) + "/" + urllib.parse.quote(msg)
            urllib.request.urlopen(u, timeout=10)
        else:
            req = urllib.request.Request(url, data=json.dumps({"title": title, "message": msg}).encode(), method="POST")
            req.add_header("Content-Type", "application/json")
            urllib.request.urlopen(req, timeout=10)
    except Exception:
        pass

def emit(kind, sess, msg):
    with open(D + "/events.jsonl", "a") as f:
        f.write(json.dumps({"t": int(time.time()), "kind": kind, "session": sess, "msg": msg}, ensure_ascii=False) + "\n")
    push(NAME.get(sess, sess), msg)

def cap(s):
    r = subprocess.run(["tmux", "capture-pane", "-p", "-J", "-t", s, "-S", "-40"], capture_output=True, text=True)
    return r.stdout if r.returncode == 0 else None

st = {s: {"text": "", "changed": time.time(), "busy": False, "quota": False, "perm": False} for s in SESS}
while True:
    now = time.time()
    for s in SESS:
        text = cap(s)
        if text is None:
            continue
        x = st[s]
        if text != x["text"]:
            x["text"], x["changed"] = text, now
        tail = "\n".join(text.splitlines()[-30:])
        stable = now - x["changed"]
        q = bool(QUOTA.search(tail))
        if q and not x["quota"]:
            emit("quota", s, NAME[s] + " 额度用尽了")
        x["quota"] = q
        pm = bool(PERM.search(tail)) and stable >= 4
        if pm and not x["perm"]:
            emit("permission", s, NAME[s] + " 在等你确认")
        x["perm"] = pm
        busy = bool(BUSY.search(tail)) if s == "cc" else stable < 6
        if busy:
            x["busy"] = True
        elif x["busy"] and stable >= (8 if s == "cc" else 25) and not q and not pm:
            emit("done", s, NAME[s] + " 任务完成了")
            x["busy"] = False
    time.sleep(3)
"""#
}
