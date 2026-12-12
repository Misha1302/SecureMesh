import hashlib,json,os,subprocess,time
from pathlib import Path
root=Path.cwd();out=root/'.local/android-kt';serial='emulator-5586';package='com.example.securemesh_client'
result={'serial':serial,'avd':'securemesh_mass_launch_actions','startedUnix':time.time(),'physicalDeviceQualification':False,'fullAndroidKtPositiveQualification':False}
def save(): (out/'device-run.json').write_text(json.dumps(result,indent=2)+'\n')
def run(args,timeout=60,check=True):return subprocess.run(args,cwd=root,check=check,capture_output=True,text=True,timeout=timeout)
def adb(*args,timeout=60,check=True):return run(['adb','-s',serial,*args],timeout,check)
def filehash(path):return hashlib.sha256(Path(path).read_bytes()).hexdigest()
def installed_hash(name):
 path=adb('shell','pm','path',package).stdout.strip().removeprefix('package:')
 assert path.startswith('/data/app/') and path.endswith('/base.apk'),path
 target=out/(name+'-installed.apk');adb('pull',path,str(target));return filehash(target)
if serial in run(['adb','devices']).stdout:raise RuntimeError('Owned emulator serial is already in use')
log=(out/'emulator.log').open('w')
p=subprocess.Popen(['emulator','-avd',result['avd'],'-port','5586','-wipe-data','-no-snapshot','-no-boot-anim','-no-window','-gpu','swiftshader_indirect','-memory','1536','-cores','2','-writable-system','-no-audio'],stdout=log,stderr=subprocess.STDOUT,start_new_session=True)
result['emulatorPid']=p.pid;save()
try:
 deadline=time.monotonic()+180
 while time.monotonic()<deadline:
  if p.poll() is not None:raise RuntimeError('Owned emulator exited before boot')
  boot=adb('shell','getprop','sys.boot_completed',timeout=10,check=False)
  if boot.returncode==0 and boot.stdout.strip()=='1':break
  time.sleep(2)
 else:raise TimeoutError('Owned emulator boot timeout')
 assert adb('shell','getprop','ro.kernel.qemu').stdout.strip()=='1'
 assert result['avd'] in adb('emu','avd','name').stdout.splitlines()
 adb('root');adb('wait-for-device');adb('shell','wm','size','1080x1920');adb('shell','wm','density','420')
 result['bootId']=adb('shell','cat','/proc/sys/kernel/random/boot_id').stdout.strip()
 probe=out/'app-debug-kt-probe.apk';adb('install','-r',str(probe),timeout=120)
 result['probeInstalledSha256']=installed_hash('probe');assert result['probeInstalledSha256']==filehash(probe)
 launch=adb('shell','am','start','-W','-n',package+'/.MainActivity');(out/'probe-launch.log').write_text(launch.stdout)
 assert any(line.strip()=='Status: ok' for line in launch.stdout.splitlines()),'Probe activity launch failed'
 deadline=time.monotonic()+60
 while time.monotonic()<deadline:
  raw=adb('shell','cat',f'/data/user/0/{package}/code_cache/securemesh-kt-probe.json',check=False)
  if raw.returncode==0:
   proof=json.loads(raw.stdout);break
  time.sleep(1)
 else:raise TimeoutError('Installed probe receipt not produced')
 (out/'installed-probe.json').write_text(json.dumps(proof,indent=2)+'\n');result['probePassed']=proof.get('passed') is True;save()
 assert result['probePassed'],proof
 adb('shell','am','force-stop',package);adb('shell','pm','clear',package)
 with (out/'prepare-emulator.log').open('w') as capture:setup=subprocess.run(['bash','tests/android/prepare-emulator.sh','28'],cwd=root,stdout=capture,stderr=subprocess.STDOUT)
 result['prepareEmulatorExitCode']=setup.returncode;save();assert setup.returncode==0
 result['productInstalledSha256']=installed_hash('product');assert result['productInstalledSha256']==filehash(out/'app-debug-combined.apk');save()
 started=time.monotonic()
 with (out/'dm-actions.log').open('w') as capture:actions=subprocess.run([str(root/'.local/venv/bin/python'),'tests/android/interop.py','actions','--port','51911'],cwd=root,stdout=capture,stderr=subprocess.STDOUT)
 result['actionsExitCode']=actions.returncode;result['actionsSeconds']=round(time.monotonic()-started,3);save();assert actions.returncode==0
 result['passed']=True
except BaseException as e:
 result['passed']=False;result['errorType']=type(e).__name__;result['error']=str(e);save();raise
finally:
 if p.poll() is None:
  # This is our Popen child and dedicated AVD; never stop another serial.
  named=adb('emu','avd','name',check=False)
  if result['avd'] in named.stdout.splitlines():adb('emu','kill',check=False)
  try:p.wait(timeout=45)
  except subprocess.TimeoutExpired:p.terminate();p.wait(timeout=15)
 result['emulatorExitCode']=p.returncode;result['finishedUnix']=time.time();save();log.close()
