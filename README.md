# mac-tailnet-join

让一台只能通过远程桌面操作的 Apple Silicon Mac 加入已有的 Tailscale 或 Headscale 网络。管理端生成一次复制命令，目标端确认控制服务器、完成登录，再按需添加 SSH 公钥。

**适用范围**：M 系列 Mac、原生终端、macOS 14 或更高版本、管理员账户，以及当前 Homebrew 和 Tailscale 支持的系统版本。目标端无需预装 Git 或 Python。使用 macOS 自带的 Bash 3.2。

> 操作期间请保持远程桌面在线。脚本不启用出口节点、不接收子网路由、不接管 DNS，不自动重启。Tailscale 会创建虚拟网卡和组网路由，仍可能与现有 VPN 或地址段冲突。若没有备用连接，请勿远程重启、注销或关闭唯一的远程桌面。

## 从管理端准备

在**已加入目标网络**的 Mac 上运行。需要可用的 `tailscale` CLI、Git 和 `plutil`。先检查仓库代码以及 `git remote -v`。

```bash
git clone https://github.com/khakhasshi/mac-tailnet-join.git
cd mac-tailnet-join
/bin/bash prepare.sh my-air
```

若还想为管理端准备 SSH 公钥登录，改用下面的命令。第二个参数必须是单行 Ed25519 **公钥**文件。省略它就不会改动目标端的 SSH 配置。

```bash
/bin/bash prepare.sh my-air "$HOME/.ssh/id_ed25519.pub"
```

将输出的最后一整行复制到**目标 Mac 的终端**并回车。命令从本仓库当前提交下载 `join.sh` 到临时目录，先校验 SHA-256，再执行。不要将这行命令发到公开聊天或 Issue：其中有控制服务器地址、设备名，选择 SSH 时还含管理端的组网 IP 和公钥。命令可能保留在剪贴板和终端历史中。

### 目标端步骤

1. 确认控制服务器是你信任的地址。若提示安装 Homebrew，确认后使用固定版本、校验过的官方安装器。命令行工具可能需要额外下载。管理员密码只在目标端系统提示中输入。
2. 按终端显示的登录链接认证。自建服务器可能要求管理员在控制端批准新设备。请勿公开登录链接、注册信息或密钥。超时后可再次运行原命令。
3. 看到 `Running` 后记下目标端的组网 IPv4 和短用户名。管理端运行 `tailscale ping <目标组网IP>` 验证可达性。通不通还取决于控制端的访问规则。
4. 如选择 SSH，先跨设备比对公钥指纹，确认后才会写入目标端当前用户的 `~/.ssh/authorized_keys`。已存在相同记录时不会重复追加。来源必须为管理端单个 `100.64.0.0/10` 范围内的 IP；此限制仅作用于新增的公钥，管理端地址改变后需更新规则。

### 开启 SSH（可选）

在目标端打开 **系统设置 → 通用 → 共享 → 远程登录**，选择「仅这些用户」，只加入需要登录的用户。不要为此启用完全磁盘访问权限。原生远程登录也可能通过局域网等其他接口接受连接，已有密码或其他公钥仍按系统规则生效。启用前应评估防火墙和账户访问策略。

在目标端查看主机指纹：

```bash
ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub
```

管理端先用下面的命令连接。替换用户名和 IP，核对主机指纹后再接受。保持远程桌面在线，直到新会话可正常使用。

```bash
ssh -o IdentitiesOnly=yes -o PasswordAuthentication=no -i ~/.ssh/id_ed25519 用户名@目标组网IP
```

文件传输可用 `sftp` 或图形化 SFTP 客户端。脚本不会开启 SMB、配置 Finder 挂载、自动信任主机指纹或改写管理端的 SSH 配置。

## 直接在目标端使用

也可以仅将审阅过的 `join.sh` 复制到目标端，进入其目录运行：

```bash
/bin/bash join.sh check
/bin/bash join.sh join --name my-air
```

根据提示输入 HTTPS 控制服务器地址，也可用 `--server https://headscale.example.org`。官方 Tailscale 服务器为 `https://controlplane.tailscale.com`。仅支持域名或 IPv4 和可选端口，不接受 URL 路径、令牌或用户信息。使用已有 Tailscale GUI、其他守护进程或残留安装时请先人工检查；不要在远程会话中盲目卸载原有 VPN。

## 维护与回退

脚本会将 Homebrew 提供的开源 `tailscale` 和 `tailscaled` 复制到 root 管理的 `/Library/MacTailnetJoin`，用系统级 LaunchDaemon 启动，状态目录只允许 root 访问。它与菜单栏版不同，需自行维护更新。启用了 FileVault 的 Mac 在冷启动时可能要先由现场人员解锁；睡眠和合盖也会影响远程访问。

在目标端的脚本目录中执行：

```bash
/bin/bash join.sh status
/bin/bash join.sh stop     # 临时停止，重启后会自动加载
/bin/bash join.sh start
/bin/bash join.sh update   # 使用 Homebrew 更新后重启服务
```

若临时脚本已清理，可以从已核对的提交重新取得 `join.sh`。如果新的网络设置影响远程桌面，从可用的终端立即执行：

```bash
sudo launchctl bootout system/org.mactailnetjoin.tailscaled
```

永久停用时先确保另有远程通道，停止服务后把 **本项目的** `/Library/LaunchDaemons/org.mactailnetjoin.tailscaled.plist` 移出 LaunchDaemons，并在控制端移除设备。可保留 `/Library/MacTailnetJoin` 以便检查；其中的 `state` 是敏感数据，切勿公开或复制到其他节点。如果安装中断，先检查这两处路径和 `sudo launchctl print system/org.mactailnetjoin.tailscaled`，不要直接覆盖已有状态。若添加过 SSH 公钥，仅移除本次增加的那一行，并按需关闭系统远程登录。

## 测试与参考

```bash
/bin/bash tests/test.sh
```

本地测试使用隔离的临时家目录和模拟服务，验证参数、LaunchDaemon plist、公钥限制、服务冲突、重复加入及服务器不匹配。不会启动真实 VPN，不能替代实际设备验收。

- [Tailscale 的 macOS 发行方式](https://tailscale.com/kb/1065/macos-variants)
- [自定义控制服务器](https://tailscale.com/kb/1507/custom-control-server)
- [Homebrew 安装要求](https://docs.brew.sh/Installation)

[MIT License](LICENSE)
