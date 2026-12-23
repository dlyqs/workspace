"""隔离的 SSH 测试端点，只监听 127.0.0.1。

用法：python ssh_password_server.py 名称 用户 密码 主机私钥 收到的密码记录
启动后输出端口。会话显示“名称 ready”，随后逐行回显。
"""
import asyncio
import sys

import asyncssh

name, user, password, host_key, received = sys.argv[1:6]


class Server(asyncssh.SSHServer):
    def begin_auth(self, username):
        return True

    def password_auth_supported(self):
        return True

    def validate_password(self, username, value):
        with open(received, "a") as log:
            log.write(value + "\n")
        return username == user and value == password


async def session(process):
    process.stdout.write(f"{name} ready\r\n")
    try:
        async for line in process.stdin:
            process.stdout.write(f"{name} got {line.strip()}\r\n")
    except (asyncssh.BreakReceived, asyncssh.TerminalSizeChanged):
        pass
    process.exit(0)


async def main():
    server = await asyncssh.create_server(
        Server, "127.0.0.1", 0, server_host_keys=[host_key], process_factory=session)
    print(server.get_port(), flush=True)
    # 测试进程退出时标准输入关闭，端点随之结束，不留后台进程。
    await asyncio.get_running_loop().run_in_executor(None, sys.stdin.read)


asyncio.run(main())
