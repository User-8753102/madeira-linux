from pathlib import Path
import shlex, subprocess
lab = Path(__file__).resolve().parent
old = lab.parent / "obelisk-hello-src"
args = shlex.split((old / "build/link-mac.sh").read_text())
args = [arg.replace(str(old/"build/fex-mac"),str(lab/"fex-build"))
           .replace(str(old/"voile/fex"),str(lab/"fex"))
           .replace(str(old/"build/fexdarwin-mac/libfexdarwin_ios.a"),str(lab/"host-build/libfexdarwin_ios.a"))
           .replace(str(old/"build/lkd-mac/lib/liblkd.a"),str(lab/"liblkd.a"))
           .replace(str(old/"build/hello-mac"),str(lab/"hello-mac"))
           .replace(str(lab.parent/"obelisk-hello/ios/ObeliskHello/App"),str(lab/"App"))
           .replace(str(lab.parent/"obelisk-hello/ios/ObeliskHello/mac"),str(lab/"mac")) for arg in args]
includes=["-I"+str(lab/"App"), "-I"+str(old/"voile/input"), "-I"+str(old/"voile/wsd")]
args[2:2] = ["-DOBH_WITH_NEPTUNE=1",*includes]
for source in ["App/WsdServer.m","App/GamepadInput.m","App/MetalCounters.m","mac/neptune-desktop.m","App/NeptuneServer.c"]:
    obj=lab/(Path(source).stem+".o")
    command=["xcrun","clang","-O2","-DOBH_WITH_NEPTUNE=1",*includes,"-c",str(lab/source),"-o",str(obj)]
    if source.endswith(".m"): command.insert(2,"-fobjc-arc")
    subprocess.run(command,check=True)
    args.append(str(obj))
neptune=lab/"neptune-mac"
args.extend(str(neptune/p) for p in ["vtest/virgl_test_server.p/meson-generated_.._.._src_gallium_u_format_table.c.o",
    "vtest/libvtest.a","src/libvirglrenderer.a","src/libvirgl.a","src/gallium/libgallium.a","src/mesa/libmesa.a"])
args.append(str(lab/"render-prefix/lib/libepoxy.a"))
for framework in ("Metal","QuartzCore","Foundation","AppKit","IOSurface","GameController"):
    args.extend(["-framework",framework])
subprocess.run(args,check=True)
