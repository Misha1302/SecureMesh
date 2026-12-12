import hashlib,json,os,subprocess,sys,time
from pathlib import Path
root=Path.cwd();out=root/'.local/android-kt';app=root/'apps/client_flutter'
mode=sys.argv[1];assert mode in ('probe','product')
files=subprocess.check_output(['git','ls-files','src/crypto_core','src/key_directory','apps/client_flutter'],text=True).splitlines()
manifest={f:hashlib.sha256((root/f).read_bytes()).hexdigest() for f in files if (root/f).is_file()}
(out/(mode+'-source-before.json')).write_text(json.dumps(manifest,indent=2)+'\n')
command=['flutter','build','apk','--debug','--no-pub','--target-platform=android-x64']
if mode=='probe':command+=['--target=tool/android_kt_probe.dart']
start=time.monotonic()
with (out/(mode+'-build.log')).open('w') as log:r=subprocess.run(command,cwd=app,stdout=log,stderr=subprocess.STDOUT)
receipt=dict(command=command,cwd=str(app),exitCode=r.returncode,seconds=round(time.monotonic()-start,3),sourceHead=subprocess.check_output(['git','rev-parse','HEAD'],text=True).strip(),cargoJobs=os.environ.get('CARGO_BUILD_JOBS'))
after={f:hashlib.sha256((root/f).read_bytes()).hexdigest() for f in manifest}
receipt['trackedInputsUnchanged']=after==manifest
(out/(mode+'-source-after.json')).write_text(json.dumps(after,indent=2)+'\n')
if r.returncode==0:
 import shutil
 apk=out/('app-debug-kt-probe.apk' if mode=='probe' else 'app-debug-combined.apk')
 shutil.copyfile(app/'build/app/outputs/flutter-apk/app-debug.apk',apk)
 receipt['apkSha256']=hashlib.sha256(apk.read_bytes()).hexdigest()
 receipt['apkPath']=str(apk)
(out/(mode+'-build.json')).write_text(json.dumps(receipt,indent=2)+'\n')
print(json.dumps(receipt))
raise SystemExit(r.returncode if r.returncode else (0 if after==manifest else 2))
