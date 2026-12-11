# onekey-install-shell
Linux debian12 常自用shell脚本.   
都在debian12 上测试过，其他系统没测试,大概率10 13 也能用。
> 由于大陆地方访问GitHub有间接性阻断,所以使用镜像加速地址 https://iilog.com , 如不放心代码可自行替换替换URL地址 "https://iilog.com" ->  "https://raw.github.com/tanpengsccd/onekey-install-shell/master" .
## 配置自动挂载硬盘（改自宝塔挂载脚本）
 ```shell
 bash <(curl -fsSL iilog.com/auto-mount-disk.sh)  # 查看 已经挂载 和 可挂载的硬盘
 bash <(curl -fsSL iilog.com/auto-mount-disk.sh)  -a # 自动挂载
 ```
## 更改服务器的出栈优先级为IPv4/IPv6

  1. 设置为IPv4优先
  ```
  bash <(wget --no-check-certificate -qO- 'https://iilog.com/set-ip-priority.sh') -4
  ```
  2. 设置为IPv6优先
  ```
  bash <(wget --no-check-certificate -qO- 'https://iilog.com/set-ip-priority.sh') -6
  ```
  3. 恢复默认
  ```
  bash <(wget --no-check-certificate -qO- 'https://iilog.com/set-ip-priority.sh') -reset
  ```
## ssh key 登陆配置 
  改自 https://github.com/P3TERX/SSH_Key_Installer.   
  -g [github的帐户名]   : 设置github的帐户名下的ssh key, 需要该github的帐户已配置ssh key.  
  -d [y/n] : 关闭/开启远程root密码登录   
  -p [ssh开放的端口]  
  ```
  bash <(curl -fsSL iilog.com/ssh.sh) -g tanpengsccd -p10022 -d y  # -g github的帐户名 -d y/n 关闭/开启远程root密码登录 -p 设置ssh开放端口
  ```
## ddns 脚本  
  改自 https://github.com/yulewang/cloudflare-api-v4-ddns
  ```
  curl -s iilog.com/cf-v4-ddns.sh | bash -s  f87a1025822be51556071ef68f1e8af10fb32 tanpengcd@gmail.com  baidu.com mynode.baidu.com # -s后跟四个参数  [CF_Global_API_KEY] [CF_Email] [二级域名] [具体域名]
  ```
## 设置 dns 

  ```
  bash <(curl -fsSL iilog.com/set-dns.sh) 1.1.1.1 8.8.8.8 2606:4700:4700::1111 2001:4860:4860::8888 -p # -p 为永久设置;否则为临时设置,重启后失效
  ```
## 设置CloudFlare的安全等级 
如设置站点 5秒盾 
  - 用法： bash <(wget --no-check-certificate -qO- 'https://iilog.com/cf-security-level.sh') admin@badiu.com apikey30be7032ba0b0d870e74e3cdcd934ef zoneidcfe29838c671fbd522bc81856e under_attack
  - 更多信息参考 https://limbopro.com/archives/ChangeSecurity-Level-setting.html
  - 官方API     https://developers.cloudflare.com/api/operations/zone-settings-change-security-level-setting
  ```
  bash <(wget --no-check-certificate -qO- 'https://iilog.com/cf-security-level.sh') admin@badiu.com yourCfApiKey yourZoneId under_attack
  ```
## 1panel V2 升级脚本
 ```
 bash <(wget --no-check-certificate -qO- 'https://iilog.com/1panelV2Upgrade.sh')  upgrade-master
 ```
## 安装 Eternal Terminal (ET)（SSH 断线自动重连，保持会话不中断）
  适配 Debian 11 / 12 / 13 与 Ubuntu（Debian 12/13 自动走官方 APT 源，Ubuntu 22.04+ 自动走官方 PPA，Debian 11 / Ubuntu 20.04 等无预编译包的系统自动回退源码编译）。
  ```shell
  # 默认安装（服务端 + 客户端，监听 TCP 2022，自动放行 ufw/firewalld）
  bash <(curl -fsSL iilog.com/install-et.sh)

  # 自定义端口
  bash <(curl -fsSL iilog.com/install-et.sh) --port 2022

  # 仅安装客户端
  bash <(curl -fsSL iilog.com/install-et.sh) --client-only

  # 卸载
  bash <(curl -fsSL iilog.com/install-et.sh) --uninstall
  ```
  - 连接示例（默认 SSH 端口 22）：`et root@服务器IP`
  - 若 SSH 为非默认端口（如 `10022`）：`et --ssh-option="Port=10022" root@服务器IP:2022`

## 安装部署 SOCKS5 / Shadowsocks 代理服务（基于 GOST v3，支持 TCP + UDP）
  适配 Debian 11 / 12 / 13 与 Ubuntu，使用独立 `gost-socks.service` 管理，自动联动放行/清理 `ufw` / `firewalld` 规则。
  - **SOCKS5**：支持随机高端口、强账密 / 免密、来源 IP 白名单、NAT 公网地址自动适配，输出 `socks5://`、Clash/Mihomo、Telegram 代理链接及 `curl` 验证命令。
  - **Shadowsocks**：支持 `aes-256-gcm`、`aes-128-gcm`、`chacha20-ietf-poly1305` 及 `2022-blake3-aes-128-gcm` / `2022-blake3-aes-256-gcm`（SS-2022 自动生成 Base64 密钥），TCP + UDP 复用单端口，适合 NAT VPS；输出 `ss://` 分享链接与 Clash/Mihomo 节点片段。
  ```shell
  # 交互式向导 / 运维管理菜单（未安装时可选 SOCKS5 或 Shadowsocks；已安装时进入管理菜单）
  bash <(curl -fsSL iilog.com/socks.sh)

  # 一键部署 SOCKS5（随机高端口 10000-60000 + 随机强账密 + 开启 TCP/UDP）
  bash <(curl -fsSL iilog.com/socks.sh) -y

  # 一键部署 SOCKS5（指定端口与账号密码）
  bash <(curl -fsSL iilog.com/socks.sh) -p 20808 -u myuser -P MyStrongPass123

  # 一键部署 Shadowsocks（默认 aes-256-gcm，TCP+UDP 单端口）
  bash <(curl -fsSL iilog.com/socks.sh) --proto ss -p 8101

  # 一键部署 Shadowsocks 2022（自动生成 16 字节 Base64 密钥）
  bash <(curl -fsSL iilog.com/socks.sh) --proto ss -p 8101 -m 2022-blake3-aes-128-gcm

  # 进阶：限制客户端来源 IP 白名单、指定出站网卡/源 IP、使用 GitHub 加速前缀
  bash <(curl -fsSL iilog.com/socks.sh) -p 20808 --allow-ip 1.2.3.4,5.6.0.0/16 --out-ip 198.51.100.10 --gh-proxy https://gh-proxy.com/

  # 查看当前状态与连接信息 / 升级内核 / 卸载服务
  bash <(curl -fsSL iilog.com/socks.sh) --info
  bash <(curl -fsSL iilog.com/socks.sh) --update
  bash <(curl -fsSL iilog.com/socks.sh) --uninstall
  ```

## 配置 Docker Compose 快捷命令 `dc`
  适配各种 Linux 发行版与新旧 Docker Compose 版本，默认创建 `/usr/local/bin/dc`（不与包管理器或系统自带的 GNU 计算器 `/usr/bin/dc` 冲突）：
  - 优先封装 `exec docker compose "$@"`，兼容任意插件安装路径，无需额外安装旧版 `docker-compose`；
  - 若未检测到 `docker compose` 插件，自动回退查找独立版 `docker-compose` 或插件二进制并创建软链接。
  ```shell
  # 默认创建 /usr/local/bin/dc
  bash <(curl -fsSL iilog.com/setup-dc.sh)

  # 自定义命令名（例如同时创建 docker-compose 或 DC）
  bash <(curl -fsSL iilog.com/setup-dc.sh) -n docker-compose

  # 卸载已创建的快捷命令
  bash <(curl -fsSL iilog.com/setup-dc.sh) --uninstall
  ```
  - 一行命令版（新机器已装好官方 Docker 时可直接粘贴终端；若当前已是 root 且未安装 `sudo`，去掉开头的 `sudo` 即可）：
    ```shell
    sudo sh -c 'rm -f /usr/local/bin/dc && printf "#!/bin/sh\nexec docker compose \"\$@\"\n" > /usr/local/bin/dc && chmod +x /usr/local/bin/dc'
    ```




