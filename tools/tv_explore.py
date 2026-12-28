"""For a single, explicitly reserved review. No system input or screen capture."""
import io
import json
import re
import time

from PIL import Image

if __package__:
    from . import tv_guard as guard
else:
    import tv_guard as guard


def review(device, folder, anchor, start=True, focus=False):
    session = guard.lease(device)
    issued = time.monotonic()
    stages = []
    def op(action):
        if action not in ("state","saved","locate","open","image","want","retry"):
            raise guard.Blocked("bad-action")
        reply = guard.adb(device,"shell",f"am broadcast -a {guard.APP}.PROFILE -p {guard.APP} --es lease {session.token} --es op explore --es arg {action}")
        match = re.search(r'Broadcast completed: result=320, data="review=([a-z]{1,16})"',reply)
        if not match:
            raise guard.Blocked("review-declined-"+action)
        if action not in ('image','state'):
            print(action, match[1], round((time.monotonic()-issued)*1000),flush=True)
        return match[1]

    def image(name):
        if not re.fullmatch("[a-z]{2,16}",name) or op("image")!="image":
            raise guard.Blocked("no-review")
        data = guard.adb(device,"exec-out","content","read","--uri",f"content://{guard.APP}.review/{session.token}",binary=True)
        if not 1024 < len(data) <= 8500000 or not data.startswith(b"\x89PNG\r\n\x1a\n"):
            raise guard.Blocked("missing-image")
        frame=Image.open(io.BytesIO(data),formats=["PNG"])
        if frame.size != (1920,1080):
            raise guard.Blocked("bad-image")
        frame.verify()
        (folder/f"{name}.png").write_bytes(data)
        stages.append({"stage":name,"ms":round((time.monotonic()-issued)*1000)})
        print(stages[-1],flush=True)
        session.invoke("ping")

    if focus:
        if __package__:
            from . import tv_frames
        else:
            import tv_frames
        if op("saved") != "ok":
            raise guard.Blocked("not-saved")
        time.sleep(1)
        if op("state") != "ready":
            raise guard.Blocked("not-ready")
        layer = tv_frames.layer_for(device)
        proof = {}
        for cycle in ("first", "repeat"):
            guard.checked(device,anchor,foreground=True)
            if op("state")!="ready":
                raise guard.Blocked("not-ready")
            # A tour of the three known public cast credits, reading area and back.
            data=tv_frames.measure(device,layer,"20 22 22 21 21 19 19 20")
            proof[cycle]=data
            tv_frames.log_summary("details",data)
            (folder/"raw.json").write_text(json.dumps(proof,indent=2),encoding="utf8")
            print(cycle, data["summary"], flush=True)
        for direction, name in [("20 22","credits"),("21 19 19","summary")]:
            guard.checked(device,anchor,foreground=True)
            if op("state")!="ready":
                raise guard.Blocked("not-ready")
            tv_frames.navigation(device,direction)
            image(name)
        guard.checked(device,anchor,foreground=True)
        if op("state")=="ready":
            tv_frames.navigation(device,"20")
            if op("state") == "ready":
                image("restored")
                if op("state") == "ready":
                    tv_frames.navigation(device,"4")
        return {"captured": True,"stages": stages}

    clicked = None
    if start:
        if op("locate")!="ok":
            raise guard.Blocked("not-home")
        time.sleep(1.35)
        image("explore")
        guard.checked(device,anchor,foreground=True)
        op("open")
        time.sleep(1.2)
        image("detail")
        if op("state")=="unsaved":
            guard.checked(device,anchor,foreground=True)
            clicked = time.monotonic()
            op("want")
    elif op("state") == "later":
        guard.checked(device,anchor,foreground=True)
        op("retry")
    previous=""
    while time.monotonic()-issued<115:
        state=op("state")
        if state!=previous:
            print("state", state, None if clicked is None else round((time.monotonic()-clicked)*1000),flush=True)
            time.sleep(.12)
            image(state)
            previous=state
        if state in {"ready","later","space","disabled","account","unclear","release","unsaved"}:
            break
        time.sleep(.65)
        if int(time.monotonic()-issued)%6==0:
            guard.checked(device,anchor,foreground=True)
    return {"captured":True,"outcome":previous,"stages":stages}
