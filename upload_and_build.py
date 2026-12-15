#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
一键上传 iOS 工程到 GitHub 并触发云端编译 IPA。

用法（在解压后的 Jianshan-1.0 文件夹里运行）：
    python upload_and_build.py
    python upload_and_build.py --repo https://github.com/你的用户名/仓库名.git
    python upload_and_build.py --repo 你的用户名/仓库名

脚本会做：
  1. 检查 Folio.xcodeproj 与 .github/workflows/build-ipa.yml 是否存在；
  2. 初始化 git 仓库（如需要）、提交全部文件到 main 分支；
  3. 推送到你指定的 GitHub 仓库（请先在 GitHub 新建一个空仓库，不要勾选 README）；
  4. push 会自动触发 Build iOS IPA (unsigned) 工作流，并打开 Actions 页面。

推送时如提示登录：Git for Windows 一般会弹出浏览器授权；
也可以输入 GitHub 用户名 + Personal Access Token 作为密码。
"""
import argparse
import os
import re
import shutil
import subprocess
import sys
import time
import webbrowser

# Windows 控制台中文输出
if os.name == "nt":
    try:
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")
        sys.stderr.reconfigure(encoding="utf-8", errors="replace")
    except Exception:
        pass


def run(cmd, cwd, check=True, quiet=False):
    if not quiet:
        print("  $ " + " ".join(cmd))
    r = subprocess.run(cmd, cwd=cwd, text=True, encoding="utf-8", errors="replace",
                       stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    out = (r.stdout or "").strip()
    if r.returncode != 0:
        if check:
            print(out)
            raise SystemExit("命令失败（%d）：%s" % (r.returncode, " ".join(cmd)))
    elif out and not quiet:
        print(out)
    return out


def normalize_repo(value):
    """接受 owner/repo、https 链接、ssh 链接，统一成 https://github.com/owner/repo.git"""
    v = value.strip()
    if not v:
        raise SystemExit("仓库地址不能为空。")
    if re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", v):
        v = "https://github.com/%s.git" % v
    if v.endswith("/"):
        v = v[:-1]
    if not v.endswith(".git") and v.startswith("http"):
        v += ".git"
    return v


def web_url_from_remote(url):
    m = re.search(r"github\.com[:/]+([^/]+)/([^/]+?)(?:\.git)?/?$", url)
    if not m:
        return None
    return "https://github.com/%s/%s/actions/workflows/build-ipa.yml" % (m.group(1), m.group(2))


def git_has_ident(repo):
    name = run(["git", "config", "user.name"], repo, check=False, quiet=True)
    email = run(["git", "config", "user.email"], repo, check=False, quiet=True)
    return bool(name.strip()) and bool(email.strip())


def main():
    ap = argparse.ArgumentParser(description="上传 iOS 工程到 GitHub 并触发云端编译 IPA")
    ap.add_argument("--repo", "-r", help="GitHub 仓库：owner/repo 或 https://github.com/owner/repo.git")
    ap.add_argument("--branch", "-b", default="main", help="分支名，默认 main")
    ap.add_argument("--no-open", action="store_true", help="不自动打开浏览器")
    args = ap.parse_args()

    root = os.path.dirname(os.path.abspath(__file__))
    os.chdir(root)

    # 1) 检查工程文件
    missing = []
    for rel in ["Folio.xcodeproj/project.pbxproj",
                os.path.join(".github", "workflows", "build-ipa.yml")]:
        if not os.path.exists(rel):
            missing.append(rel)
    if missing:
        print("✗ 当前目录缺少以下文件：")
        for m in missing:
            print("   - " + m)
        print("请先完整解压 Jianshan-1.0-iOS-MOD.zip，"
              "并确认 .github 文件夹已解压出来（Windows 需在资源管理器勾选“显示隐藏的项目”）。")
        raise SystemExit(1)

    if not shutil.which("git"):
        raise SystemExit("✗ 未检测到 git。请先安装 Git for Windows：https://git-scm.com/download/win")

    print("工程目录：" + root)
    print("=" * 56)

    # 2) 用户提供仓库地址
    repo = args.repo
    if not repo:
        print("请先在 GitHub 新建一个空仓库（不要勾选 README / .gitignore / License）。")
        print("然后输入仓库地址，例如：你的用户名/jianshan-ios")
        try:
            repo = input("仓库地址：").strip()
        except (EOFError, KeyboardInterrupt):
            print("\n已取消。")
            return 1
    repo = normalize_repo(repo)
    branch = args.branch.strip() or "main"
    print("目标仓库：" + repo)
    print("目标分支：" + branch)
    print("=" * 56)

    # 3) 初始化仓库
    if not os.path.isdir(".git"):
        print("\n[1/4] 初始化 git 仓库…")
        run(["git", "init", "-b", branch], root, check=False, quiet=True)
        if not os.path.isdir(".git"):
            run(["git", "init"], root, quiet=True)
        else:
            run(["git", "checkout", "-B", branch], root, check=False, quiet=True)
    else:
        print("\n[1/4] 检测到已有 .git 目录，沿用现有仓库。")
        run(["git", "checkout", "-B", branch], root, check=False, quiet=True)

    # 没有全局 git 身份时，只给本仓库设置一个占位身份，不动全局配置
    if not git_has_ident(root):
        print("  （未检测到 git 用户名/邮箱，仅在本仓库设置占位身份）")
        run(["git", "config", "user.name", "Jianshan Builder"], root, quiet=True)
        run(["git", "config", "user.email", "jianshan-builder@users.noreply.github.com"], root, quiet=True)

    # 4) 提交全部文件（包括隐藏的 .github 目录）
    print("\n[2/4] 添加并提交全部文件（含 .github）…")
    run(["git", "add", "-A"], root, quiet=True)
    staged = subprocess.run(["git", "diff", "--cached", "--quiet"], cwd=root).returncode != 0
    if staged:
        msg = time.strftime("Upload Jianshan iOS %Y-%m-%d %H:%M")
        run(["git", "commit", "-m", msg], root)
    else:
        print("  没有新的改动需要提交。")

    # 5) 设置远程仓库（origin）
    print("\n[3/4] 设置远程仓库…")
    remotes = run(["git", "remote"], root, check=False, quiet=True).split()
    if "origin" in remotes:
        cur = run(["git", "remote", "get-url", "origin"], root, check=False, quiet=True).strip()
        if cur != repo:
            print("  已有 origin，更新为：" + repo)
            run(["git", "remote", "set-url", "origin", repo], root, quiet=True)
        else:
            print("  origin 已指向：" + repo)
    else:
        run(["git", "remote", "add", "origin", repo], root, quiet=True)
        print("  已添加 origin：" + repo)

    # 6) 推送，push 会自动触发工作流
    print("\n[4/4] 推送到 GitHub（push 后会自动运行云端编译）…")
    print("  如果弹出登录窗口请用浏览器授权；也可用 GitHub 用户名 + Personal Access Token。")
    try:
        r = subprocess.run(["git", "push", "-u", "origin", branch], cwd=root)
        if r.returncode != 0:
            print("\n  远端已有历史记录，首次推送被拒绝，改用强制覆盖推送（只覆盖该仓库的 %s 分支）…" % branch)
            r = subprocess.run(["git", "push", "-u", "origin", branch, "--force"], cwd=root)
    except KeyboardInterrupt:
        print("\n推送已取消。")
        return 1
    if r.returncode != 0:
        print("\n✗ 推送失败。常见原因：")
        print("  1. 仓库不是空仓库（创建时勾了 README）→ 建议新建一个空仓库，或手动执行：")
        print("       git pull --rebase origin %s" % branch)
        print("       git push -u origin %s" % branch)
        print("  2. 登录失败 → 用 Personal Access Token 代替密码"
              "（GitHub → Settings → Developer settings → Personal access tokens，勾选 repo 权限）。")
        print("  3. 仓库地址写错 → 重新运行脚本并用 --repo 指定正确地址。")
        return 1

    actions_url = web_url_from_remote(repo)
    print("\n" + "=" * 56)
    print("✓ 上传完成，工作流已由本次 push 自动触发。")
    if actions_url:
        print("Actions 页面：" + actions_url)
        print("说明：工作流在仓库 Actions 标签页 → Build iOS IPA (unsigned) 中查看；")
        print("      完成后在该次运行页面底部的 Artifacts 下载 Jianshan-1.0-unsigned-ipa。")
        if not args.no_open:
            try:
                webbrowser.open(actions_url)
                print("已尝试在浏览器打开 Actions 页面。")
            except Exception:
                pass
    else:
        print("请打开 GitHub 仓库的 Actions 页面查看 Build iOS IPA (unsigned)。")
    print("=" * 56)
    return 0


if __name__ == "__main__":
    sys.exit(main())
