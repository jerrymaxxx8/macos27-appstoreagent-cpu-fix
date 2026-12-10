<div align="center">

# macOS 27.0：`appstoreagent` 和 `dasd` 持续高 CPU

**macOS 27.0 上，一个每周执行的 App Store 后台任务总把下次执行时间排到过去，于是陷入循环。本文讲清原因，并给出检查和止住它的命令。**

[![macOS 27.0](https://img.shields.io/badge/affected-macOS%2027.0%20(26A428)-cf222e?logo=apple&logoColor=white)](#一台-mac-上的时间线)
[![27.0.1 已修复](https://img.shields.io/badge/fixed%20here%20in-macOS%2027.0.1%20(26A434)-2da44e?logo=apple&logoColor=white)](#修好了吗)
[![许可证：MIT](https://img.shields.io/badge/license-MIT-0969da)](LICENSE)

[English](README.md) · **简体中文**

[现象](#现象) · [原因](#原因) · [检查](#检查是否在循环) · [临时办法](#临时办法) · [修好了吗](#修好了吗) · [时间线](#一台-mac-上的时间线)

</div>

> [!NOTE]
> 这是 2026 年 9 月至 10 月在一台 Mac 上处理这个问题的记录，附当时的日志和命令。Apple 没有公开说明这个缺陷及其修复，下面的原因是根据系统日志推断的。临时办法会修改一个 App Store 的私有设置，请自行判断风险。

## 现象

- 打开的软件和平时一样，CPU 占用却一直很高。后台任务调度器 `dasd` 约占 **110% CPU**，`PerfPowerServices`、`launchd`、`notifyd` 和 `appstoreagent` 也跟着升高。
- **重启 Mac 没用。**
- 强制退出 `appstoreagent` 只能缓解一会儿：系统会按需重新启动它，CPU 占用随之回来。
- 不是升级 macOS 27.0 当天出现的，而是几天后、新的一周开始时才出现。

## 原因

<p align="center"><img src="docs/assets/reset-loop_zh.svg" alt="dasd 在预约时间到达后运行 appstoreagent 的 ArcadeResetPO 任务，任务计算下一周的起点。正常情况是下周日；macOS 27.0 上保存的却是已经过去的本周日 0:00，任务立刻再次到期，陷入循环。" width="100%"></p>

App Store 代理有一个每周执行的后台任务 `com.apple.appstored.ArcadeResetPO`，用于重置 Apple Arcade 的使用统计。它的下次执行时间保存在 App Store 偏好设置的 `ArcadePayoutResetDate` 里，时间一到，`dasd` 就会启动这个任务。

1. 任务每次执行后，会计算下一周的起点并保存。正常情况下是下周日，也就是一周之后。
2. 在 macOS 27.0 上，它算出的却是**本周的起点**，而这个时间已经过去了。日志里反复出现同一个过去的日期：

   ```text
   Next weekStart is: 2026-09-20 00:00:00+0800
   ```

3. 排在过去的任务会立刻到期，于是 `dasd` 再次启动它，它又保存了同一个过去的日期，如此循环。出问题的 Mac 上，一次 5 分钟的日志查询统计到 **38,767** 条相同的记录。

其他现象也都能由此解释：

- **为什么重启没用：** 过去的日期保存在偏好设置文件里，重启后它依然在过去，循环照旧继续。
- **为什么强制退出没用：** 结束的只是进程，日期还停在过去。任何程序需要它时，`launchd` 和 XPC 都会重新启动 `appstoreagent`，循环随即恢复。
- **为什么升级几天后才出现：** 有缺陷的代码随 macOS 27.0 一起装上，但当时保存的日期还在未来。升级后的第一个周起点，即本地时间 9 月 20 日（周日）0:00，很可能就是这个任务第一次在新代码下运行。日志字段叫 `weekStart`，与此吻合。
- **为什么可能早上才出现，而不是零点：** 后台任务保证不早于预约时间运行，但不保证准点（[Apple：`earliestBeginDate`](https://developer.apple.com/documentation/backgroundtasks/bgtaskrequest/earliestbegindate)）。Mac 睡眠时，任务会在唤醒后才执行。

## 检查是否在循环

本节命令都是只读的。

```sh
# 运行附带的检查脚本：系统版本、换算成本地时间的预约日期、最近的任务提交次数和 CPU
zsh scripts/check.sh
```

也可以分步执行：

```sh
# 1. 看哪些进程在占 CPU
top -l 2 -s 1 -o cpu -n 8 -stats pid,command,cpu | tail -9

# 2. 看这个每周任务的下次执行时间。保存的是 UTC 时间：
#    2026-09-19 16:00:00 +0000 就是北京时间 2026-09-20 00:00。
defaults read com.apple.appstored ArcadePayoutResetDate

# 3. 统计最近 5 分钟 dasd 提交这个任务的次数。
#    正常是 0 或 1；循环时会不停提交。
log show --last 5m --style compact --info \
  --predicate 'process == "dasd" AND eventMessage CONTAINS "Submitted BGSystemTask" AND eventMessage CONTAINS "ArcadeResetPO"' \
  | grep -c '^20'

# 4. 看 appstoreagent 算出的周起点（注意是否是已经过去的时间）
log show --last 1h --style compact --info \
  --predicate 'process == "appstoreagent" AND eventMessage CONTAINS "weekStart"' | tail -5
```

如果 `dasd` 排在 `top` 前列、保存的日期在过去且一直不变、第 3 步的次数很大，就是这个问题。

## 临时办法

把保存的日期往后推一周，再重启一次代理，让它读到新日期。

```sh
# 1. 保存当前值
defaults read com.apple.appstored ArcadePayoutResetDate | tee ~/ArcadePayoutResetDate-before.txt

# 2. 把任务排到一周之后
defaults write com.apple.appstored ArcadePayoutResetDate -date "$(date -u -v+7d '+%Y-%m-%dT%H:%M:%SZ')"

# 3. 重启一次代理；需要时 launchd 会自动重新启动它
killall appstoreagent

# 4. 观察几分钟
zsh scripts/check.sh
```

在出问题的 Mac 上，这样做之后：

- 修改后的几分钟内没有再出现循环日志，保存的日期也一直保持在未来。
- `dasd`、`PerfPowerServices` 和 `appstoreagent` 回落到 0.0–0.1% CPU。
- `appstoreagent` 被系统重新启动后一直正常运行。说明问题出在过期的日期，而不是这个代理本身。

### 需要知道的

- **这是临时绕过，不是修复。** 新日期一到，任务会在同样的代码下再次运行。在 macOS 27.0 上，循环正好一周后（9 月 27 日，周日）又出现了，只能再推一次。
- **推一周，不要推几个月。** 曾试过推后四周，写入成功了，但 App Store 启动时代理判定这个日期无效，改回了下一个周起点：

  ```text
  Scheduled date 2026-10-18 00:00:00+0800 is invalid
  Next weekStart is 2026-09-27 00:00:00+0800
  ```

- **不需要撤销。** 这个办法只改变任务的下次执行时间。系统修好后会自己写入新的值。不要把旧值写回去：旧值正是引起循环的那个过去的日期。
- **只备份这一项。** 完整导出的 `com.apple.appstored` 设置里有 `ArcadeDeviceID` 等设备标识，不要分享出去。

### 不推荐的做法

当时流传的其他办法，要么太粗暴，要么没有触及原因：

| 做法 | 问题 |
| :-- | :-- |
| 反复强制退出 `appstoreagent` | 会被按需重新启动，日期仍在过去 |
| 用 `launchctl disable` 禁用 `appstoreagent`、`SIGSTOP` 暂停它，或用脚本不停结束它 | 可能影响 App Store 的下载、安装和更新 |
| 清理 App Store 缓存 | 不会改变保存的日期 |
| 关闭自动更新 | 不会改变保存的日期 |

## 修好了吗

在出问题的这台 Mac 上，**从 macOS 27.0.1（26A434）起已经修好**。Apple 对 27.0.1 的说明只提到一般性的错误修复（[macOS 27 更新说明](https://support.apple.com/en-us/127257)），所以这个结论依据的是系统自己的表现：

- 2026 年 10 月 4 日，升级 27.0.1 之后，任务在 10:12:08 执行，系统自行把下次安排到当天 15:00；15:00:05 再次执行后，又排到了 10 月 11 日。全程 CPU 正常。
- 2026 年 12 月在 macOS 27.2.1 上：一周内 `dasd` 只提交了 2 次这个任务，`appstoreagent` 在 3 天 7 小时里一共只用了 11 秒 CPU 时间。

如果你还在 27.0，请升级 macOS。在那之前，临时办法每次能止住循环一周。

## 一台 Mac 上的时间线

时间均为北京时间（UTC+8）。

| 日期 | 事件 |
| :-- | :-- |
| 2026 年 9 月 16 日 | 安装 macOS 27.0（26A428） |
| 9 月 20 日，周日 | 早上起 CPU 持续偏高，`dasd` 约 110–112%，重启无效。日志反复出现 `Next weekStart is: 2026-09-20 00:00:00+0800` |
| 9 月 20 日 | 日期推后一周，到 9 月 27 日 0:00，循环停止 |
| 9 月 21 日 | 尝试推后四周到 10 月 18 日，App Store 启动时被判定无效，改回 9 月 27 日 |
| 9 月 27 日，周日 | 下一个周起点到来，循环再次出现；日期再推一周，到 10 月 4 日 |
| 9 月 29 日 | 安装 macOS 27.0.1（26A434） |
| 10 月 4 日 | 任务 10:12 执行，并自行排到 15:00，随后排到 10 月 11 日，没有循环 |
| 10 月 30 日、11 月 30 日 | 安装 macOS 27.2、27.2.1，未再复发 |

## 参考资料

- [Fixing macOS high CPU usage in the dasd process](https://ye-yu.com/blog/fixing-macos-high-cpu-usage-in-dasd-process-with-antigravity)：同样的 `ArcadeResetPO` 循环和同样的临时办法
- [macos27-beta-issues：`appstoreagent` 后台任务重试循环](https://github.com/jizhi0v0/macos27-beta-issues/blob/main/issues/apple-appstoreagent-bgtask-retry-loop.md)
- [Apple：`BGTaskRequest.earliestBeginDate`](https://developer.apple.com/documentation/backgroundtasks/bgtaskrequest/earliestbegindate)
- [Apple：macOS 27 更新说明](https://support.apple.com/en-us/127257)

## 许可证

[MIT](LICENSE)。本项目与 Apple 无关。Apple、App Store、Apple Arcade 和 macOS 是 Apple Inc. 的商标。
