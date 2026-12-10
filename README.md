<div align="center">

# macOS 27.0: `appstoreagent` and `dasd` stuck at high CPU

**A weekly App Store background task on macOS 27.0 kept rescheduling itself into the past and ran in a loop. This explains why, and gives the commands to check for it and stop it.**

[![macOS 27.0](https://img.shields.io/badge/affected-macOS%2027.0%20(26A428)-cf222e?logo=apple&logoColor=white)](#timeline-on-one-mac)
[![Fixed in 27.0.1](https://img.shields.io/badge/fixed%20here%20in-macOS%2027.0.1%20(26A434)-2da44e?logo=apple&logoColor=white)](#is-it-fixed)
[![License: MIT](https://img.shields.io/badge/license-MIT-0969da)](LICENSE)

**English** · [简体中文](README_zh.md)

[Symptoms](#symptoms) · [Cause](#cause) · [Check](#check-for-the-loop) · [Workaround](#workaround) · [Is it fixed?](#is-it-fixed) · [Timeline](#timeline-on-one-mac)

</div>

> [!NOTE]
> This is a write-up of what happened on one Mac in September and October 2026, with the logs and commands used at the time. Apple has not documented this bug or its fix, so the cause below is inferred from system logs. The workaround changes one private App Store setting; use it at your own risk.

## Symptoms

- CPU use stays high although you are running the same apps as usual. `dasd` (the background-task scheduler) uses about **110% CPU**, and `PerfPowerServices`, `launchd`, `notifyd` and `appstoreagent` rise with it.
- **Restarting the Mac does not help.**
- Force-quitting `appstoreagent` helps for a moment. The system starts it again on demand, and the CPU use comes back.
- It started a few days after installing macOS 27.0, at the start of a new week, not on the day of the update.

## Cause

<p align="center"><img src="docs/assets/reset-loop.svg" alt="dasd runs appstoreagent's ArcadeResetPO task when its time comes; the task computes the next week start. Normally that is next Sunday. On macOS 27.0 it saved this Sunday 00:00, which had already passed, so the task was due again at once and ran in a loop." width="100%"></p>

The App Store agent has a weekly background task, `com.apple.appstored.ArcadeResetPO`, which resets Apple Arcade usage reporting. Its next run time is stored in the App Store preferences as `ArcadePayoutResetDate`, and `dasd` starts the task once that time has passed.

1. Each time the task runs, it computes the start of the next week and saves it. Normally that is next Sunday, a week ahead.
2. On macOS 27.0 it computed **the start of the current week**, which had already passed. The log showed the same past date again and again:

   ```text
   Next weekStart is: 2026-09-20 00:00:00+0800
   ```

3. A task scheduled in the past is due immediately, so `dasd` started it again, it saved the same past date again, and so on. A five-minute log query on the affected Mac counted **38,767** identical events.

This explains the other symptoms:

- **Why restarting does not help.** The past date is saved in a preference file. After a restart it is still in the past, so the loop resumes.
- **Why force-quitting does not help.** It ends the process but leaves the date in the past. `launchd` and XPC start `appstoreagent` again whenever something needs it, and the loop resumes.
- **Why it began days after the update.** The faulty code was installed with macOS 27.0, but the stored date was still in the future. The first week start after the update, Sunday 20 September 00:00 local time, was most likely the first time the task ran under the new code. The log field is named `weekStart`, which fits this.
- **Why it can start in the morning, not at midnight.** Background tasks run no earlier than their scheduled time, but not necessarily on time ([Apple: `earliestBeginDate`](https://developer.apple.com/documentation/backgroundtasks/bgtaskrequest/earliestbegindate)). A sleeping Mac runs them after it wakes.

## Check for the loop

Everything in this section is read-only.

```sh
# Run the bundled check: macOS version, the stored date in local time, recent submissions of the task, and CPU
zsh scripts/check.sh
```

Or run the pieces yourself:

```sh
# 1. Which processes use the CPU
top -l 2 -s 1 -o cpu -n 8 -stats pid,command,cpu | tail -9

# 2. When the weekly task is next due. The value is in UTC:
#    2026-09-19 16:00:00 +0000 is 2026-09-20 00:00 in UTC+8.
defaults read com.apple.appstored ArcadePayoutResetDate

# 3. How often dasd submitted the task in the last 5 minutes.
#    Normally 0 or 1. During the loop it is submitted continuously.
log show --last 5m --style compact --info \
  --predicate 'process == "dasd" AND eventMessage CONTAINS "Submitted BGSystemTask" AND eventMessage CONTAINS "ArcadeResetPO"' \
  | grep -c '^20'

# 4. The week start the agent computed (look for a date that is already past)
log show --last 1h --style compact --info \
  --predicate 'process == "appstoreagent" AND eventMessage CONTAINS "weekStart"' | tail -5
```

You are seeing this bug if `dasd` is near the top of `top`, the stored date is in the past and stays there, and the count in step 3 is large.

## Workaround

Move the stored date one week into the future, then restart the agent once so that it reads the new date.

```sh
# 1. Keep the current value
defaults read com.apple.appstored ArcadePayoutResetDate | tee ~/ArcadePayoutResetDate-before.txt

# 2. Schedule the task for one week from now
defaults write com.apple.appstored ArcadePayoutResetDate -date "$(date -u -v+7d '+%Y-%m-%dT%H:%M:%SZ')"

# 3. Restart the agent once. launchd starts it again when it is needed.
killall appstoreagent

# 4. Check the result for a few minutes
zsh scripts/check.sh
```

What happened after this on the affected Mac:

- No more loop messages appeared in the minutes after the change, and the stored date stayed in the future.
- `dasd`, `PerfPowerServices` and `appstoreagent` went back to 0.0–0.1% CPU.
- `appstoreagent` was started again by the system and kept running normally. The problem was the stale date, not the agent itself.

### Things to know

- **This is a workaround, not a fix.** When the new date arrives, the task runs again under the same code. On macOS 27.0 the loop came back exactly one week later, on Sunday 27 September, and the date had to be moved again.
- **Move it by one week, not by months.** A date four weeks ahead was written successfully, but when the App Store started, the agent rejected it and saved the next week start instead:

  ```text
  Scheduled date 2026-10-18 00:00:00+0800 is invalid
  Next weekStart is 2026-09-27 00:00:00+0800
  ```

- **Nothing needs to be undone.** The workaround only changes when the task next runs. Once macOS is fixed, the system replaces the value with its own. Do not write back the old value: it is the past date that caused the loop.
- **Back up only this value.** A full export of `com.apple.appstored` contains device identifiers such as `ArcadeDeviceID`. Do not share it.

### Not recommended

Other workarounds circulated at the time. They are either blunter or do not address the cause:

| Approach | Problem |
| :-- | :-- |
| Force-quitting `appstoreagent` repeatedly | It is started again on demand; the date stays in the past |
| `launchctl disable` for `appstoreagent`, `SIGSTOP`, or a script that keeps killing it | Can break App Store downloads, installs and updates |
| Clearing App Store caches | Does not change the stored date |
| Turning off automatic updates | Does not change the stored date |

## Is it fixed?

On the affected Mac, **yes, since macOS 27.0.1 (26A434)**. Apple's notes for 27.0.1 mention only general bug fixes ([About macOS 27 updates](https://support.apple.com/en-us/127257)), so this is based on the system's own behavior:

- On 4 October 2026, after updating to 27.0.1, the task ran at 10:12:08 and the system scheduled the next run itself, for 15:00 that day. At 15:00:05 it ran again and scheduled the next run for 11 October. CPU stayed normal throughout.
- On macOS 27.2.1 in December 2026, `dasd` submitted the task twice in a week, and `appstoreagent` used 11 seconds of CPU time in 3 days and 7 hours.

If you are still on 27.0, update macOS. Until then, the workaround stops the loop for a week at a time.

## Timeline on one Mac

Times are UTC+8.

| Date | Event |
| :-- | :-- |
| 16 Sep 2026 | macOS 27.0 (26A428) installed |
| 20 Sep, Sun | High CPU from the morning; `dasd` at about 110–112%. A restart did not help. The log repeated `Next weekStart is: 2026-09-20 00:00:00+0800` |
| 20 Sep | Date moved one week, to 27 Sep 00:00. Loop stopped |
| 21 Sep | Date moved four weeks, to 18 Oct. Rejected at App Store startup and reset to 27 Sep |
| 27 Sep, Sun | Loop returned at the next week start. Date moved one week, to 4 Oct |
| 29 Sep | macOS 27.0.1 (26A434) installed |
| 4 Oct | Task ran at 10:12 and rescheduled itself for 15:00, then for 11 Oct. No loop |
| 30 Oct, 30 Nov | macOS 27.2 and 27.2.1 installed. No recurrence |

## References

- [Fixing macOS high CPU usage in the dasd process](https://ye-yu.com/blog/fixing-macos-high-cpu-usage-in-dasd-process-with-antigravity): the same `ArcadeResetPO` loop and the same workaround
- [macos27-beta-issues: `appstoreagent` background task retry loop](https://github.com/jizhi0v0/macos27-beta-issues/blob/main/issues/apple-appstoreagent-bgtask-retry-loop.md)
- [Apple: `BGTaskRequest.earliestBeginDate`](https://developer.apple.com/documentation/backgroundtasks/bgtaskrequest/earliestbegindate)
- [Apple: About macOS 27 updates](https://support.apple.com/en-us/127257)

## License

[MIT](LICENSE). Not affiliated with Apple. Apple, App Store, Apple Arcade and macOS are trademarks of Apple Inc.
