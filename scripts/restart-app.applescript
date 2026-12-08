-- 「一键重启」的图形外壳：双击不弹终端窗口。
--
-- 只做一件事：把 scripts/restart.command 点火到后台，然后立刻退出。
-- 为什么不等它：`do shell script` 一旦执行，外壳进程就成了那条链路的家长，
-- 外壳被系统回收 / 超时，构建就会跟着断在半路（实测踩过一次）。nohup 之后
-- 子进程过继给 launchd，外壳死了也不影响。
--
-- 结果由脚本自己报：成功＝新窗口自己打开（脚本最后 open 包）；失败＝脚本弹
-- 一个带日志尾巴的系统对话框，并把还能用的旧包开回来。
--
-- 编译：scripts/make-restart-app.sh → dist/重启 yguangbxiu-cli.app

on run
    set bundlePOSIX to POSIX path of (path to me)

    try
        -- 外壳住在 <repo>/dist/ 里，所以往上两级就是仓库根。
        set repoRoot to do shell script "cd " & quoted form of bundlePOSIX & " && cd ../.. && pwd"
    on error errMsg
        display alert "找不到仓库目录" message errMsg as critical
        return
    end try

    set launcher to repoRoot & "/scripts/restart.command"

    try
        do shell script "test -x " & quoted form of launcher
    on error
        display alert "找不到重启脚本" message launcher & return & return & "确认仓库还在原位置，或先手动跑一次 scripts/run.sh。" as critical
        return
    end try

    display notification "正在打包并重启，完成后新窗口会自己打开…" with title "yguangbxiu-cli" subtitle "一键重启"

    try
        -- 输出已经由脚本自己 tee 进 ~/Library/Logs/yguangbxiu-cli/restart.log。
        do shell script "RESTART_UI=1 nohup " & quoted form of launcher & " >/dev/null 2>&1 &"
    on error errMsg
        display alert "启动重启脚本失败" message errMsg as critical
    end try
end run
