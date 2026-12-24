"""V23. Offline source audit and RGB8 sRGB fixture checks. No app data is modified."""
from pathlib import Path
import csv, sys, re, io, argparse
HERE = Path(__file__).resolve().parent
COLORS = "000000 FFFFFF 808080 404040 FF0000 00FF00 0000FF 007AFF 2563EB F59E0B 1D273B FAF8F2 EFF6EE 1E2126 18352B D8D3C8".split()
def audit(root):
    if not (root / "ios-app/Modules/SFMetalRenderer").exists():
        raise SystemExit("Pass the SampiFolio-ios repository with --root")
    patterns = {
        "deviceRGB":r"CGColorSpaceCreateDeviceRGB\(",
        "explicitSpace":r"CGColorSpace\.sRGB|\.colorspace\s*=",
        "renderer":r"UIGraphicsImageRenderer(?:Format)?\(",
        "components":r"\.getRed\(",
        "format":r"\.(?:bgra|rgba)8Unorm",
        "alpha":r"\.sourceRGBBlendFactor|\.destinationRGBBlendFactor|\*= 0\.45",
        "theme":r"func paperBackgroundColor|func resolvedColors|\.resolvedColors\(|theme\.isDark \? 0\.22|paperTheme\.pageARGB"
    }
    writer=csv.writer(sys.stdout,lineterminator="\n")
    writer.writerow(["文件","行号","检查类别","源码（仅定位，非缺陷结论）"])
    for base in ("ios-app/App/Sources","ios-app/Modules"):
        for path in sorted((root/base).rglob("*")):
            if path.suffix not in (".swift",".metal") or "Tests" in path.parts: continue
            for n,line in enumerate(path.read_text(encoding="utf-8-sig").splitlines(),1):
                if line.strip().startswith("//"): continue
                for name,rx in patterns.items():
                    if re.search(rx,line):
                        writer.writerow([path.relative_to(root).as_posix(),n,name,line.strip()])
def data():
    from PIL import Image, ImageCms
    return Image,ImageCms,ImageCms.ImageCmsProfile(ImageCms.createProfile("sRGB"))
def make(path):
    Image,_,profile=data()
    im=Image.new("RGB",(1024,1024))
    for i,h in enumerate(COLORS):
        x,y=i%4*256,i//4*256
        im.paste("#"+h,(x,y,x+256,y+256))
    im.save(path,format="PNG",icc_profile=profile.tobytes())
def check(path,limit):
    Image,cms,srgb=data()
    im=Image.open(path)
    if im.format!="PNG" or im.mode not in ("RGB","RGBA") or im.width!=im.height or im.width<64 or path.read_bytes()[24]!=8:
        raise ValueError("Expected aligned square RGB(A) 8-bit PNG, >=64px")
    if im.mode=="RGBA" and im.getextrema()[3]!=(255,255):
        raise ValueError("Opaque chart required")
    icc=im.info.get("icc_profile")
    if icc and "srgb" in im.info: raise ValueError("Conflicting PNG tags")
    if icc:
        src=cms.ImageCmsProfile(io.BytesIO(icc))
        name=cms.getProfileDescription(src).strip()
        if "srgb" not in name.lower() or "linear" in name.lower():
            raise ValueError("Review embedded profile: "+name)
        im=cms.profileToProfile(im.convert("RGB"),src,srgb,outputMode="RGB")
    elif "srgb" in im.info:
        name="sRGB chunk"
        im=im.convert("RGB")
    else: raise ValueError("Untagged PNG")
    worst=0
    print("Profile:",name)
    for i,h in enumerate(COLORS):
        x,y=[int((v+.5)*im.width/4) for v in (i%4,i//4)]
        expected=bytes.fromhex(h)
        err=max(abs(a-b) for u in range(x-2,x+3) for v in range(y-2,y+3)
                for a,b in zip(expected,im.getpixel((u,v))))
        worst=max(worst,err)
        print(h,bytes(im.getpixel((x,y))).hex().upper(),err)
    print("max channel error:",worst)
    return int(worst>limit)
if __name__=="__main__":
    if hasattr(sys.stdout,"reconfigure"): sys.stdout.reconfigure(encoding="utf-8")
    p=argparse.ArgumentParser()
    p.add_argument("action",choices=["audit","make","check"])
    p.add_argument("file",type=Path,nargs="?",default=HERE/"sRGB-16.png")
    p.add_argument("--root",type=Path,default=HERE.parents[3])
    p.add_argument("--limit",type=int,choices=range(0,256),default=1)
    args=p.parse_args()
    if args.action=="audit": audit(args.root)
    elif args.action=="make": make(args.file)
    else:
        try: sys.exit(check(args.file,args.limit))
        except (ValueError,OSError) as exc: sys.exit(str(exc))
