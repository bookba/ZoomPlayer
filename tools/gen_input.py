"""Writes ZoomPlayer/portable_config/input.conf (the key bindings).
Every single-key shortcut is also bound on the Thai Kedmanee layout, so shortcuts work whichever
keyboard language is active.  usage: python tools/gen_input.py [output path]"""
import os, sys
TH = dict(zip("1234567890-=qwertyuiop[]asdfghjkl;'zxcvbnm,./",
 "ๅ/-ภถุึคตจขชๆไำพะัีรนยบลฟหกดเ้่าสวงผปแอิืทมใฝ"))
B = [
 ("# ZoomPlayer keys. Thai-layout keys are listed too, so shortcuts work whichever keyboard language is active.", None),
 ("SPACE", "script-message zp-play"), ("PLAYPAUSE", "script-message zp-play"), ("PLAY", "script-message zp-play 1"), ("PAUSE", "set pause yes"),
 ("MBTN_LEFT", "script-binding zoomplayer/drag"),
 ("MBTN_LEFT_DBL", "script-message zp-dbl"),
 ("Ctrl+MBTN_LEFT", "script-binding zoomplayer/region"),
 ("MBTN_RIGHT", "script-message zp-panel"),
 ("MBTN_MID", "script-message zp-reset-view"),
 # mouse wheel zooms; a touchpad moves the picture with two fingers and zooms with a pinch (Ctrl+wheel)
 ("WHEEL_UP", "script-binding zoomplayer/wheel"), ("WHEEL_DOWN", "script-binding zoomplayer/wheel"),
 ("WHEEL_LEFT", "script-binding zoomplayer/wheel"), ("WHEEL_RIGHT", "script-binding zoomplayer/wheel"),
 ("Ctrl+WHEEL_UP", "script-binding zoomplayer/wheel"), ("Ctrl+WHEEL_DOWN", "script-binding zoomplayer/wheel"),
 ("Ctrl+WHEEL_LEFT", "ignore"), ("Ctrl+WHEEL_RIGHT", "ignore"),
 ("Ctrl+t", "script-message zp-touchpad"),
 ("RIGHT", "script-message zp-seek 1"), ("LEFT", "script-message zp-seek -1"),
 ("Shift+RIGHT", "script-message zp-seek-by 1"), ("Shift+LEFT", "script-message zp-seek-by -1"),
 ("Ctrl+RIGHT", "script-message zp-seek-by 30"), ("Ctrl+LEFT", "script-message zp-seek-by -30"),
 ("MBTN_FORWARD", "script-message zp-seek 1"), ("MBTN_BACK", "script-message zp-seek -1"),
 ("UP", "script-message zp-volume 5"), ("DOWN", "script-message zp-volume -5"),
 ("Ctrl+UP", "script-message zp-speed 1.25"), ("Ctrl+DOWN", "script-message zp-speed 0.8"), ("Ctrl+BS", "script-message zp-speed 0"),
 (".", "repeatable script-message zp-frame 1"), (",", "repeatable script-message zp-frame -1"),
 ("Shift+WHEEL_DOWN", "script-binding zoomplayer/wheel"), ("Shift+WHEEL_UP", "script-binding zoomplayer/wheel"),
 ("Shift+WHEEL_LEFT", "ignore"), ("Shift+WHEEL_RIGHT", "ignore"),
 ("g", "script-message zp-slowmo"), ("j", "script-message zp-strip"),
 ("[", "script-message zp-step -1"), ("]", "script-message zp-step 1"),
 ("=", "script-message zp-zoom 0.5"), ("+", "script-message zp-zoom 0.5"),
 ("-", "script-message zp-zoom -0.5"),
 ("0", "script-message zp-reset-view"), ("KP0", "script-message zp-reset-view"), ("BS", "script-message zp-reset-view"),
 ("9", "script-message zp-actual"), ("4", "script-message zp-rotate"),
 ("f", "cycle fullscreen"), ("ESC", "set fullscreen no"), ("ENTER", "cycle fullscreen"),
 ("m", "cycle mute"),
 ("TAB", "script-message zp-panel"),
 ("z", "script-message zp-adj brightness -1"), ("x", "script-message zp-adj brightness 1"),
 ("c", "script-message zp-adj contrast -1"), ("v", "script-message zp-adj contrast 1"),
 ("b", "script-message zp-adj shadows -1"), ("n", "script-message zp-adj shadows 1"),
 ("1", "script-message zp-adj gamma -1"), ("2", "script-message zp-adj gamma 1"),
 ("5", "script-message zp-adj highlights -1"), ("6", "script-message zp-adj highlights 1"),
 ("7", "script-message zp-adj deblock -1"), ("8", "script-message zp-adj deblock 1"),
 ("k", "script-message zp-adj saturation -1"), ("l", "script-message zp-adj saturation 1"),
 ("a", "script-message zp-adj sharp -1"), ("s", "script-message zp-adj sharp 1"),
 ("q", "script-message zp-adj deblur -1"), ("w", "script-message zp-adj deblur 1"),
 ("e", "script-message zp-adj radius -1"), ("r", "script-message zp-adj radius 1"),
 ("t", "script-message zp-adj noise -1"), ("y", "script-message zp-adj noise 1"),
 ("d", "script-message zp-compare"),
 ("i", "script-message zp-region-clear"), ("u", "script-message zp-adapt"), ("Ctrl+u", "script-message zp-viz"),
 ("p", "script-message zp-scaler"),
 ("h", "script-message zp-browse"), ("PGUP", "script-message zp-clip -1"), ("PGDWN", "script-message zp-clip 1"),
 ("o", "script-message zp-open"), ("Ctrl+o", "script-message zp-open"),
 ("F1", "script-message zp-preset normal"), ("F2", "script-message zp-preset clear"),
 ("F3", "script-message zp-preset dark"), ("F4", "script-message zp-preset deblur"),
 ("F5", "script-message zp-preset shadow"), ("F6", "script-message zp-preset night"), ("F7", "script-message zp-preset backlit"),
 ("F12", "script-message zp-update"),
 ("Ctrl+s", "script-message zp-shot"),
 ("Ctrl+q", "quit"), ("Ctrl+w", "quit"), ("CLOSE_WIN", "quit"), ("POWER", "quit"),
]
OUT = sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "ZoomPlayer", "portable_config", "input.conf")
out=[]; used=set()
def add(k,c):
    if k in used: return
    used.add(k); out.append(f"{k} {c}")
for k,c in B:
    if c is None: out.append(k); continue
    add(k,c)
    if len(k)==1 and k.isalpha(): add(k.upper(),c)
for k,c in B:
    if c and len(k)==1 and k in TH and TH[k] not in used and k not in "-=/" :
        add(TH[k],c)
# Thai keys for '-' and '=' (ข and ช) map to zoom
add(TH['-'],"script-message zp-zoom -0.5"); add(TH['='],"script-message zp-zoom 0.5")
open(OUT,"w",encoding="utf-8").write("\n".join(out)+"\n")
print(len(out))
