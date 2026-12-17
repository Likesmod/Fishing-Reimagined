"""Optional local single-player input helper. Sends one R tap on a fresh KEEP scene log request.
Run before starting the game. Ctrl+C stops it. No admin, network, game memory access or injection DLL.
"""
import argparse, ctypes as C, ctypes.wintypes as W, os, re, sys, time
def stamp(): return time.strftime('%H:%M:%S')+'.%03d'%(int(time.time()*1000)%1000)
from pathlib import Path
MARK = re.compile(rb'\[Fishing KEEP Scene v(?:0\.36|1\.[0-9]+)\.[0-9]+\] RELEASE_R_REQUEST \| id=(\d+)\s*$')
STOP = re.compile(rb'\[Fishing KEEP Scene v(?:0\.36|1\.[0-9]+)\.[0-9]+\] (END \||RELEASE CONFIRMED \|)')

def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--vodka',type=Path,required=True)
    p.add_argument('--exe',type=Path,required=True)
    args=p.parse_args()
    if os.name!='nt': sys.exit('Windows only.')
    if not args.vodka.is_dir() or not args.exe.is_file(): sys.exit('Check the VODKA and game exe paths.')
    expected=os.path.normcase(os.path.realpath(args.exe))
    user=C.WinDLL('user32',use_last_error=True); kernel=C.WinDLL('kernel32',use_last_error=True)
    user.GetForegroundWindow.restype=W.HWND
    user.GetWindowThreadProcessId.argtypes=[W.HWND,C.POINTER(W.DWORD)]
    kernel.OpenProcess.argtypes=[W.DWORD,W.BOOL,W.DWORD]; kernel.OpenProcess.restype=W.HANDLE
    kernel.QueryFullProcessImageNameW.argtypes=[W.HANDLE,W.DWORD,W.LPWSTR,C.POINTER(W.DWORD)]; kernel.QueryFullProcessImageNameW.restype=W.BOOL
    kernel.CloseHandle.argtypes=[W.HANDLE]
    user.GetAsyncKeyState.argtypes=[C.c_int]; user.GetAsyncKeyState.restype=C.c_short
    class KEYBDINPUT(C.Structure):
        _fields_=[('wVk',W.WORD),('wScan',W.WORD),('dwFlags',W.DWORD),('time',W.DWORD),('dwExtraInfo',C.c_size_t)]
    class MOUSEINPUT(C.Structure):
        _fields_=[('dx',W.LONG),('dy',W.LONG),('mouseData',W.DWORD),('dwFlags',W.DWORD),('time',W.DWORD),('dwExtraInfo',C.c_size_t)]
    class HARDWAREINPUT(C.Structure):
        _fields_=[('uMsg',W.DWORD),('wParamL',W.WORD),('wParamH',W.WORD)]
    class UNION(C.Union):
        _fields_=[('ki',KEYBDINPUT),('mi',MOUSEINPUT),('hi',HARDWAREINPUT)]
    class INPUT(C.Structure):
        _fields_=[('type',W.DWORD),('u',UNION)]
    user.SendInput.argtypes=[W.UINT,C.POINTER(INPUT),C.c_int]; user.SendInput.restype=W.UINT
    def foreground_game():
        hwnd=user.GetForegroundWindow(); pid=W.DWORD()
        if not hwnd or not user.GetWindowThreadProcessId(hwnd,C.byref(pid)): return False
        h=kernel.OpenProcess(0x1000,False,pid.value)
        if not h: return False
        try:
            buf=C.create_unicode_buffer(32768); n=W.DWORD(len(buf))
            return bool(kernel.QueryFullProcessImageNameW(h,0,buf,C.byref(n))) and os.path.normcase(os.path.realpath(buf.value))==expected and user.GetForegroundWindow()==hwnd
        finally: kernel.CloseHandle(h)
    def send(flags):
        ev=INPUT(type=1); ev.u.ki=KEYBDINPUT(0,0x13,flags,0,0) # physical R scan code, US/AU QWERTY
        return user.SendInput(1,C.byref(ev),C.sizeof(ev))==1
    def tap():
        if not foreground_game() or any(user.GetAsyncKeyState(k)&0x8000 for k in (0x52,0x10,0x11,0x12,0x5B,0x5C)):
            print('SKIP: game not foreground or R/modifier held',flush=True); return
        if not send(0x8): print('R keydown rejected by Windows',flush=True); return
        try: time.sleep(.12)
        finally:
            if not send(0xA): print('WARNING: R keyup failed; tap physical R',flush=True)
        print(stamp()+' R tap sent; game acceptance not verified',flush=True)
    # Start at EOF on existing logs; never replay old requests.
    state={}
    for path in args.vodka.glob('vise*.log'):
        try:
            st=path.stat(); state[path]=(st.st_ino,st.st_size,b'')
        except OSError: pass
    print('KEEP release helper READY. Leave this window open, then launch the game. Ctrl+C to stop.',flush=True)
    last_send=0.0
    try:
        while True:
            for path in args.vodka.glob('vise*.log'):
                try:
                    st=path.stat(); ino,offset,partial=state.get(path,(st.st_ino,0,b''))
                    if st.st_ino!=ino or st.st_size<offset: offset=0; partial=b''
                    if st.st_size==offset: continue
                    with path.open('rb') as f: f.seek(offset); data=f.read(); pos=f.tell()
                    lines=(partial+data).split(b'\n'); state[path]=(st.st_ino,pos,lines.pop())
                    # A delayed batch or a completed scene must never fire an old request.
                    if time.time()-st.st_mtime>1.0: continue
                    request=None
                    for line in lines:
                        m=MARK.search(line)
                        if m: request=m.group(1)
                        if STOP.search(line): request=None
                    if request and time.monotonic()-last_send>4:
                        last_send=time.monotonic(); print(stamp()+' Fresh KEEP request '+request.decode(),flush=True); tap()
                except OSError: continue
            time.sleep(.04)
    except KeyboardInterrupt: print('\nHelper stopped.')
if __name__=='__main__': main()
