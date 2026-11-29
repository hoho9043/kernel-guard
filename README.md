# Kernel Guard

为 Debian/Ubuntu VPS 管理**第三方预编译内核的安装与 GRUB 试启动**。它不下载“最新版本”、不构建 BBR 内核，也不把第三方源码重新命名为官方 stable。

这份工具针对实际遇到的故障：新内核安装成功，但在小内存 KVM VPS 上无法启动。当前可用内核必须保留；软件包校验成功**不代表硬件兼容或启动成功**。

## 一键安装管理工具

在 Debian/Ubuntu 上执行（需要先有 `curl`、`sudo`；root 用户可将 `sudo bash` 改为 `bash`）：

```bash
curl -fsSL https://raw.githubusercontent.com/hoho9043/kernel-guard/main/install.sh | sudo bash
```

安装器只安装 **Kernel Guard 工具和 APT 依赖**，不是“自动升级内核”。安装后运行：

```bash
sudo kernel-guard menu
# 或只读检查
kernel-guard status
```

希望先审阅安装器时，可以下载后再执行：

```bash
curl -fL https://raw.githubusercontent.com/hoho9043/kernel-guard/main/install.sh -o install.sh
less install.sh
sudo bash install.sh
```

安装位置是 `/usr/local/bin/kernel-guard`，工具文件保存在 `/usr/local/lib/kernel-guard/releases/`。安装器固定下载确定的 Git 提交并核对内置 SHA256，校验失败不会替换已安装工具；旧工具版本和上次启动器保留用于人工回退。每次更新安装器中的固定提交时，也必须同步更新校验值并运行测试。

公开 URL 的 `main/install.sh` 会随仓库维护更新；脚本自带的哈希不能替代对安装器本身的信任。如果要求完全固定版本，可将 URL 的 `main` 换成审核过的提交 SHA。没有建立 APT 仓库，不会添加第三方 APT 软件源或自动更新任务。

默认通过 `apt-get` 安装 ca-certificates、curl、python3、psmisc、util-linux、initramfs-tools-core；不会升级全部系统，不会删除锁文件，不会安装任何 kernel image，不会修改 GRUB，也不会重启。存在包管理锁时不会强行解锁；APT 安装事务至多等待 60 秒后报错。

隔离测试可用 `bash install.sh --prefix /absolute/test/path --skip-deps`，但此模式不替你安装依赖，也不意味着 macOS 或其他操作系统支持内核管理。

## 使用条件

- Debian/Ubuntu、APT/dpkg、GRUB 2，使用常规 `update-grub` 菜单结构。
- 需要 Bash、Python 3、`psmisc`（fuser）、`util-linux`（flock）、`initramfs-tools-core` 和已有 GRUB 工具。管理脚本不自动安装依赖，一键安装器可安装 APT 依赖。
- 不适用于容器、供应商强制指定内核、systemd-boot 或直接 kernel boot。遇到不支持的菜单格式会停止。
- 试启动前必须能使用供应商 VNC/串口控制台，并有备份。脚本**不能保证新内核挂死后自动重启**。

## 1. 先检查

```bash
bash kernel-guard.sh status
```

无参数同样只执行检查。`bbr` 是算法名称，不能仅凭它确认 BBR v1/v3；本工具不修改网络算法。

## 2. 准备经过审核的软件包

明确完整 release（例如 `7.3.6+`），使用一个全新目录，只放同一 release 的 `linux-image` 和可选的 `linux-headers` `.deb`，以及可信来源的 `SHA256SUMS`：

```text
<64位SHA256>  linux-image-7.3.6+_具体版本_amd64.deb
<64位SHA256>  linux-headers-7.3.6+_具体版本_amd64.deb
```

**不要直接照用这个示例版本**：它在原 VPS 上启动失败；这里仅演示 release 格式。

SHA256SUMS 应来自你信任并核对过的发布记录，最好配合签名验证。对刚下载的未知包自行运行 `sha256sum`，只能记录现状，不能证明来源安全。软件包的安装脚本会以 root 执行；此工具没有对内核及其维护脚本做完整安全审计。

若没有维护自定义内核的必要，优先使用发行版签名仓库提供的受支持内核。这不是一个通用的第三方包信任系统。

## 3. 校验与安装

```bash
bash kernel-guard.sh verify RELEASE /absolute/path/to/packages
bash kernel-guard.sh install RELEASE /absolute/path/to/packages
# 上一条仅校验和显示计划；明确执行安装才加 --apply：
sudo bash kernel-guard.sh install RELEASE /absolute/path/to/packages --apply
```

校验包括：清单完整、SHA256、架构、包名/release 一致、拒绝符号链接和路径穿越、拒绝目录中混入旧 `.deb`。当前版本只接受精确命名的 image/headers；需要 common headers、发行版元包或其他依赖的方案，应人工评估，不要重命名包绕过校验。

实际安装会先检查 dpkg 状态及锁、备份 GRUB，再固定当前运行内核，复制到 root 专用暂存目录并重新校验，最后通过 APT 安装指定包。APT 可以从现有仓库解决依赖，但不能自动移除软件包；仍会显示事务并要求确认。不会执行通配符 `dpkg -i *.deb`，不会自动升级全部系统。

备份和暂存文件保存在 `/var/lib/kernel-guard/`。安装可能触发包的 postinst；脚本失败时不会强杀 APT/dpkg、删除锁文件或承诺自动恢复包事务。先检查错误、确认包管理状态，再决定下一步。

## 4. 一次性试启动

```bash
sudo bash kernel-guard.sh trial RELEASE
```

长期默认仍为当前运行的旧内核；只通过 `grub-reboot` 设置下一次启动。工具本身不执行 reboot。确认 VNC 可用后，由你手动重启。

如果新内核挂死，可能需要在供应商控制台强制重启并手动选择旧内核。**不是自动无人值守回滚**；GRUB 一次性启动依赖其环境块可正常写回，供应商引导路径和文件系统也可能影响它。

## 5. 确认或恢复

新内核启动后，检查 `uname -r`、磁盘挂载、网络以及 HY2/网站等业务，再执行：

```bash
sudo bash kernel-guard.sh confirm RELEASE
```

只有正在运行目标内核、且有匹配试启动记录，才能确认默认项。

如已回到可用旧内核，可执行：

```bash
sudo bash kernel-guard.sh keep-current
```

脚本只管理 `/etc/default/grub.d/zz-kernel-guard.cfg`，保留其他配置。会验证生成的默认项；如果有更靠后的配置覆盖它，则报错，需人工审查。

## 与旧一键脚本的区别

| 旧行为 | 本项目 |
| --- | --- |
| 按 kernel.org 标签自动下载第三方包 | 明确 release 与可信软件包清单 |
| 下载目录内所有 `.deb` 一起安装 | 清单与包元数据匹配，仅指定包 |
| 安装后提示直接重启 | 固定可用旧内核，再手动一次性试启动 |
| 未检查失败却输出安装完成 | 失败即停止，完成后验证启动文件与默认项 |
| 源码分支与版本标签可能不一致 | 不构建、不改写内核版本号 |

## 开发与发布

```bash
bash -n kernel-guard.sh
python3 -m unittest discover -s tests -v
# Linux 上另可运行：
shellcheck kernel-guard.sh install.sh
```

测试使用临时目录和模拟包元数据，不安装内核、不写系统 GRUB。CI 同样不执行内核安装。尚未经过真实 VPS 的完整“安装—试启动—确认”测试，发布前应先在可丢弃的 VM 验证。

项目已公开。通过 PR、固定提交和 CI 管理变更；一键入口仅安装工具，不自动构建或发布所谓“最新 stable + BBR3”。内核安装与真实试启动仍需在可丢弃 VM 上进一步验证。不要上传 VPS 密码、SSH 私钥、代理节点配置或现有服务器备份。
