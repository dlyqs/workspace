"""Phase 8 本机样本。new 只创建新目录，check 只读固定清单里的仓库。"""

import argparse
import os
import re
import subprocess
import tempfile
from pathlib import Path
from statistics import median


HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2] / "dist" / "ui-p8"
PRODUCTS = ("Old", "New", "Web")
ROUNDS = ("Check", "Load", "Save", "Send")
IGNORE = {".gitignore": ".idea/\n.DS_Store\n.vscode/\n"}


def atlas():
    """三处变更按文件分开。每个查询的两次命中在同一文件，避免依赖结果排序。"""
    base = {**IGNORE, "Start.txt": "Atlas\nRoute planner\nSTART\n"}
    for i in range(1, 13):
        base[f"Ports/{i:02}/index.ts"] = (
            f"// Port {i:02}\nexport const berth = {i + 30}\n\n"
            f"export const zone = {i % 3}\nexport const dock = {i + 20}\n"
            f"export const gate = {(37 * i + 11) % 89 + 10}\n"
        )
    terms = ("reef-04", "pine-29", "tide-53", "dune-76")
    lines = [f"Station {n:02}" for n in range(1, 101)]
    for word, first, second in zip(terms, (3, 17, 28, 41), (85, 62, 93, 74)):
        lines[first - 1] += f" · {word} · inbound"
        lines[second - 1] += f" · {word} · pier {second + 14}"
    base["Stations.txt"] = "\n".join(lines) + "\n"
    changes = {}
    for name, old, new in (("Cache", 10, 16), ("Route", 21, 24), ("Retry", 32, 36)):
        path = f"{name}.ts"
        base[path] = f"// {name}\nexport const limit = {old}\nexport const delay = 8\n"
        changes[path] = f"// {name}\nexport const limit = {new}\nexport const delay = 9\n"
    staged = {**base, "Retry.ts": changes["Retry.ts"]}
    return base, staged, {**base, **changes}


def partial(number, *, demo=False):
    name = ROUNDS[number]
    source, test = f"{name}.ts", f"{name}.spec.ts"
    if demo:
        source, test = "Route.swift", "RouteTests.swift"
    prefix = "let" if demo else "export const"
    base = {**IGNORE, source: f"{prefix} retries = 1\n{prefix} timeout = 30\n",
            test: f"{prefix} expectedRetries = 1\n"}
    staged = {path: text.replace(" = 1\n", f" = {3 + number}\n") for path, text in base.items()}
    work = {**staged, source: staged[source].replace("30", str(60 + number)),
            "Notes.md": "# Local notes\n\nKeep this draft out of the commit.\n"}
    return base, staged, work


def samples():
    harbor = {**IGNORE, "Start.txt": "Harbor\nKeep the terminal here.\n"}
    yield "Demo/Harbor", "trial/harbor", (harbor, harbor, harbor)
    yield "Demo/Atlas", "trial/atlas", atlas()
    yield "Demo/Pause", "trial/pause", partial(0, demo=True)
    for product in PRODUCTS:
        yield f"{product}/Atlas", "trial/atlas", atlas()
        for number in range(4):
            yield f"{product}/D{number}", f"trial/d{number}", partial(number)


def git(repo, *args):
    # 不继承调用者的 Git 目录、配置、凭据或环境变量。永远不向上发现仓库。
    env = dict(HOME=HOME, PATH="/usr/bin:/bin", LC_ALL="C", GIT_CONFIG_NOSYSTEM="1",
               GIT_CONFIG_GLOBAL="/dev/null", GIT_ALLOW_PROTOCOL="file", GIT_OPTIONAL_LOCKS="0",
               GIT_TERMINAL_PROMPT="0", GIT_NO_LAZY_FETCH="1", GIT_NO_REPLACE_OBJECTS="1",
               GIT_AUTHOR_DATE="2026-01-01T00:00:00Z", GIT_COMMITTER_DATE="2026-01-01T00:00:00Z")
    command = ["/usr/bin/git", "--git-dir=.git", "--work-tree=.", "-c", "core.fsmonitor=false",
               "-c", "core.hooksPath=/dev/null", *args]
    return subprocess.check_output(command, cwd=repo, env=env, text=True, timeout=15).rstrip("\n")


def create(repo, branch, versions):
    repo.mkdir(parents=True)
    git(repo, "init", "-q", "-b", branch, "--template=", "--object-format=sha1")
    for key, value in (("user.name", "Workspace Trial"), ("user.email", "trial@example.invalid"),
                       ("commit.gpgSign", "false"), ("core.hooksPath", "/dev/null"),
                       ("core.fsmonitor", "false"), ("protocol.allow", "never")):
        git(repo, "config", "--local", key, value)
    previous = {}
    for step, files in enumerate(versions):
        for name, contents in files.items():
            if previous.get(name) != contents:
                path = repo / name
                path.parent.mkdir(exist_ok=True, parents=True)
                path.write_text(contents, encoding="utf-8")
        if step < 2:
            git(repo, "add", "--", ".")
        if step == 0:
            git(repo, "commit", "-q", "-m", "Start local trial")
        previous = files
    # 在用户操作前留存根提交与目标树。检查时无需写入索引或对象。
    start = git(repo, "rev-parse", "HEAD")
    target = git(repo, "write-tree")
    (repo / ".git/ui-p8").write_text(f"{start}\n{target}\n", encoding="ascii")


def require(condition, message):
    if not condition:
        raise ValueError(message)


def check(repo, branch, versions):
    meta = repo / ".git"
    stamp = meta / "ui-p8"
    require(stamp.resolve() == stamp and stamp.is_file(), "缺少本批标记或路径含链接")
    start, target = stamp.read_text(encoding="ascii").splitlines()
    require(all(re.fullmatch("[0-9a-f]{40}", oid) for oid in (start, target)), "样本标记异常")
    require(git(repo, "symbolic-ref", "HEAD") == f"refs/heads/{branch}", "分支不符")
    require(not git(repo, "remote"), "样本不得配置远端")
    _, staged, work = versions
    history = git(repo, "rev-list", "--parents", "HEAD").splitlines()
    done = len(history) == 2
    if done:
        require("Notes.md" in work and history[0].split()[1:] == [start], "不应新增提交或父提交不符")
        require(git(repo, "rev-parse", "HEAD^{tree}") == target, "本次提交树与原暂存版本不符")
    require(history[-1:] == [start] and len(history) <= 2, "起点或提交次数不符")
    require(not git(repo, "diff", "--cached", "--name-only", target, "--"), "索引变化")
    require(git(repo, "ls-files", "--others", "--exclude-standard").splitlines()
            == sorted(work.keys() - staged.keys()), "未跟踪文件不符")
    for name, contents in work.items():
        path = repo / name
        require(path.resolve() == path and path.is_file() and not os.access(path, os.X_OK)
                and path.read_bytes() == contents.encode(), f"工作区 {name} 有变化")
    if done:
        return f"只提交原暂存树，保留超时与 Notes.md · {history[0][:12]}"
    return "初始状态"


def summary(record):
    # 只统计完整的三次记录。空格、错误或未完成的轮次不参与达标判断。
    rows = {}
    for line in record.splitlines():
        if not line.startswith("|"):
            continue
        parts = [cell.strip() for cell in line.strip().removeprefix("|").removesuffix("|").split("|")]
        if not re.fullmatch(r"(Old|New|Web)-[1-3][ABCD]", parts[0]):
            continue
        key, *values = parts
        require(key not in rows and len(values) == 7, f"请检查 {key} 的列数或重复行")
        rows[key] = values
    for task in "ABCD":
        stats = {}
        for product in PRODUCTS:
            keys = [f"{product}-{n}{task}" for n in (1, 2, 3)]
            data = [rows.get(key, [""] * 7) for key in keys]
            if not all(row[2] == "完成" for row in data):
                print(product, task, "／".join(row[2] or "待测" for row in data), "不计算中位数")
                continue
            for key, (sec, actions, _, misses, repeats, wait, _) in zip(keys, data):
                require(all(re.fullmatch(r"[0-9]+(\.[0-9]+)?", x) for x in (sec, wait))
                        and 0 < float(sec) < float("inf") and float(wait) <= float(sec)
                        and all(x.isdecimal() for x in (actions, misses, repeats)) and int(actions) > 0,
                        f"请核对 {key} 的秒数、动作、误选、重做和等待")
            time = median(float(row[0]) for row in data)
            count = median(int(row[1]) for row in data)
            stats[product] = (time, count)
            print(product, task, f"中位 {time:g} 秒，{count} 次动作")
        if "New" in stats:
            seconds, actions = stats["New"]
            for other in ("Old", "Web"):
                if other in stats:
                    ref, count = stats[other]
                    print(f"  相对 {other} 用时减少 {(1-seconds/ref):+.2%}，动作减少 {count-actions:+d}")
    print("仅统计手填数据。请另核对结果、提交树、真机记录及用户结论。")


def new_run():
    ROOT.mkdir(parents=True, exist_ok=True)
    for n in range(1, 10000):
        folder = ROOT / f"run{n:02}"
        try:
            folder.mkdir(mode=0o700)
        except FileExistsError:
            continue
        return folder
    raise ValueError("没有可用编号")


def main():
    choices = {key: (branch, versions) for key, branch, versions in samples()}
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="action", required=True)
    commands.add_parser("new", help="另建一套全新样本，保留旧目录")
    inspect = commands.add_parser("check", help="核对全套，或指定如 Demo/Pause、New/D1")
    inspect.add_argument("run")
    inspect.add_argument("sample", nargs="?", choices=choices)
    commands.add_parser("summary", help="统计本批记录中的用时和动作中位数").add_argument("run")
    args = parser.parse_args()
    require(ROOT.resolve() == ROOT, "输出路径含链接，已停止")
    if args.action == "new":
        folder = new_run()
        for key, (branch, versions) in choices.items():
            create(folder / key, branch, versions)
        template = (HERE / "record.md").read_text(encoding="utf-8")
        (folder / "record.md").write_text(template.replace("RUN_ID", folder.name), encoding="utf-8")
    else:
        require(re.fullmatch(r"run[0-9]{2,4}", args.run), "请给出批次编号，如 run01")
        folder = ROOT / args.run
        if args.action == "summary":
            record = folder / "record.md"
            require(record.resolve() == record, "记录路径含链接")
            return summary(record.read_text(encoding="utf-8"))
        if args.sample:
            choices = {args.sample: choices[args.sample]}
    print(folder)
    for key, (branch, versions) in choices.items():
        print(key, end=" ", flush=True)
        print(check(folder / key, branch, versions))


if __name__ == "__main__":
    os.umask(0o077)
    with tempfile.TemporaryDirectory(prefix="workspace-p8-") as HOME:
        try:
            main()
        except (ValueError, OSError, subprocess.SubprocessError) as error:
            raise SystemExit(f"停止核对，保留现场。{error}") from None
