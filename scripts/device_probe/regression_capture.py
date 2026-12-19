"""Read-only USB capture of explicit on-device perception regressions.

Does not launch, install, kill, pair, enable accessibility or delete device data.
Run before explicitly launching Cloud Code with --cloudcode-perception-regression.
"""
import argparse
import asyncio
import datetime as dt
import json
import pathlib
import re


def now():
    return dt.datetime.now(dt.timezone.utc).isoformat()


async def capture(out, seconds):
    from pymobiledevice3.lockdown import create_using_usbmux
    from pymobiledevice3.services.afc import AfcService
    from pymobiledevice3.services.os_trace import OsTraceService
    from pymobiledevice3.services.syslog import SyslogService
    from pymobiledevice3.services.dvt.instruments.dvt_provider import DvtProvider
    from pymobiledevice3.services.dvt.instruments.sysmontap import Sysmontap

    out.mkdir(parents=True, exist_ok=False)
    async with await create_using_usbmux(autopair=False, connection_type="USB") as device:
        deadline = asyncio.get_running_loop().time() + seconds

        async def snapshots(device):
            async with AfcService(device) as afc:
                regression_pattern = re.compile(r"PerceptionRegression-[A-Fa-f0-9-]{36}")
                existing_regressions = {
                    name for name in await afc.listdir("/")
                    if regression_pattern.fullmatch(name)
                }
                with (out / "processes.jsonl").open("w", encoding="utf-8") as log:
                    downloaded = set()
                    while asyncio.get_running_loop().time() < deadline:
                        # os_trace's PID-list request is one-shot on iOS 16; reconnect per snapshot.
                        async with OsTraceService(device) as trace:
                            processes = (await trace.get_pid_list()).get("Payload", {})
                        own = [{"pid": pid, **info} for pid, info in processes.items()
                               if "CloudCode" in info.get("ProcessName", "")]
                        log.write(json.dumps({"time": now(), "processes": own}) + "\n")
                        log.flush()
                        for name in await afc.listdir("/"):
                            if not regression_pattern.fullmatch(name) or name in existing_regressions:
                                continue
                            local = out / name
                            local.mkdir(exist_ok=True)
                            for filename in await afc.listdir("/" + name):
                                if not re.fullmatch(r"[a-z0-9-]+\.(json|jpg)", filename):
                                    continue
                                remote = "/" + name + "/" + filename
                                if remote in downloaded:
                                    continue
                                info = await afc.stat(remote)
                                if int(info.get("st_size", 0)) > 8 * 1024 * 1024:
                                    continue
                                (local / filename).write_bytes(await afc.get_file_contents(remote))
                                downloaded.add(remote)
                        await asyncio.sleep(1)

        async def system_log(device):
            pattern = re.compile(r"CloudCode|com\.cloudcode|Vision|CoreVideo|CoreML|IOSurface|CVPixel|jetsam|amfid|Sandbox.*deny", re.I)
            with (out / "syslog.jsonl").open("w", encoding="utf-8") as log:
                async with SyslogService(device) as service:
                    async for line in service.watch():
                        if isinstance(line, bytes):
                            line = line.decode("utf-8", "replace")
                        if pattern.search(line):
                            log.write(json.dumps({"time": now(), "line": line[:16384]}, ensure_ascii=False) + "\n")
                            log.flush()
                        if log.tell() >= 32 * 1024 * 1024:
                            return

        async def resources(device):
            try:
                async with DvtProvider(device) as dvt, await Sysmontap.create(dvt, interval=1000) as tap:
                    with (out / "resources.jsonl").open("w", encoding="utf-8") as log:
                        async for rows in tap.iter_processes():
                            own = [r for r in rows if "CloudCode" in str(r.get("name", ""))]
                            if own:
                                log.write(json.dumps({"time": now(), "processes": own}, default=str) + "\n")
                                log.flush()
            except Exception as error:
                (out / "resource-capture-error.txt").write_text(type(error).__name__, encoding="utf-8")

        async def isolated(operation):
            # Lockdown's request/response stream must not be shared by concurrent service starts.
            async with await create_using_usbmux(autopair=False, connection_type="USB") as client:
                await operation(client)

        tasks = [asyncio.create_task(isolated(fn)) for fn in (snapshots, system_log, resources)]
        try:
            async with asyncio.timeout(seconds):
                await asyncio.gather(*tasks)
        except TimeoutError:
            pass
        finally:
            for task in tasks:
                task.cancel()
            await asyncio.gather(*tasks, return_exceptions=True)
    print(json.dumps({"out": str(out), "completedAt": now()}))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", required=True, type=pathlib.Path)
    parser.add_argument("--seconds", type=int, default=240, choices=range(1, 601))
    args = parser.parse_args()
    asyncio.run(capture(args.out, args.seconds))
