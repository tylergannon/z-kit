from desktop import desktop, windows, Window, await_line, time, signal, type_text
seed = ["pear","500","red xpear","5","1000"]
exe="./zig-out/bin/restart"
with desktop("tiled") as env:
    old=Window(exe,env,seed+["normal"])
    try:
        print(await_line(old.proc),await_line(old.proc))
        for i in range(5):
            new=Window(exe,env,seed+["transparent"])
            try:
                print("preparation:",await_line(new.proc),await_line(new.proc))
                time.sleep(.05)
                print("prepared",windows(env))
                start=time.monotonic()
                old.close()
                new.proc.send_signal(signal.SIGUSR2)
                last=None
                for _ in range(100):
                    rects=windows(env)
                    if rects!=last: print(round((time.monotonic()-start)*1e3,1),rects)
                    last=rects
                    if rects.get(new.proc.pid)==(0,0,1000,700,True): break
                print(await_line(new.proc))
                time.sleep(.12)
                new.proc.send_signal(signal.SIGUSR1)
                print("settled",await_line(new.proc))
            except:
                new.close()
                raise
            old=new
        type_text(env,"y")
        old.proc.send_signal(signal.SIGUSR1)
        print("typed",await_line(old.proc))
    finally:
        old.close()
