# 超级终端连接只读诊断工具 2026-11-30

用于排查电脑管家已安装，但超级终端发现不到手机、扫码显示感叹号，以及 Windows 10 蓝牙可连而扫码失败的反馈。

**这是诊断工具，不是扫码修复包。** 本次不更换 `pcmanager14-test1` 的安装器、核心 DLL 或运行补丁；目前尚未定位这些反馈的共同根因。

## 使用

1. 下载并完整解压 `huawei-pc-manager-connection-diagnostics-20261130.zip`。
2. 在故障电脑上打开电脑管家，复现一次，再双击 `Run-Diagnostics.cmd`。
3. 查看 `Reports\Run-...` 下的 `report.json` 和 `report.txt`，检查后提供给维护者。工具不自动上传、不自动提权，也不修改服务、驱动、防火墙或权限。

Windows 10 用户还应说明“蓝牙连接”是系统配对成功，还是电脑管家已能投屏或传文件。这两种情况的优先排查方向不同。

报告包含网卡/驱动、Wi-Fi Direct 角色能力、服务状态、有限权限信息、补丁哈希和加载观察，以及近期补丁日志的分类计数；不输出原始日志、账号、二维码、SSID、MAC、IP 或序列号。

## 本次验证

英文/中文解析、未知状态、隐私样本、服务查询失败和连接方式分类测试通过；本机 Windows 11 下的 Windows PowerShell 5.1 与 PowerShell 7 只读采集通过。尚未在发生问题的 Windows 10 电脑上实测，不能据此宣称已修复扫码连接。

详细原因分类、操作条件、字段说明与官方依据见 ZIP 内 `README.md` 或[仓库诊断说明](https://github.com/mihahu/huawei-pc-manager-bootstrap/blob/pcmanager14-adaptation/docs/connection-diagnostics.md)。

感谢 [hamflx](https://github.com/hamflx/huawei-pc-manager-bootstrap) 的原始项目及 [wornik](https://github.com/wornik/huawei-pc-manager-bootstrap) 的修复工作，来源说明见仓库 `CREDITS.md`。
