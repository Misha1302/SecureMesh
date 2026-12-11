import json,os,signal,subprocess,time
from pathlib import Path
root=Path.cwd()
base=root/'.local/android-final/cold-series-target'
base.mkdir(exist_ok=True)
serial='emulator-5586'
expected='72c888ef4b42b117ce707a1d05703ee8bb7d8f2bd79b5a16655dbf6528658dff'
results=[]
def adb(*args,timeout=20):
 return subprocess.check_output(['adb','-s',serial,*args],text=True,stderr=subprocess.STDOUT,timeout=timeout)
for number in range(1,4):
 folder=base/f'run-{number}';folder.mkdir(exist_ok=True)
 receipt={'run':number,'freshBootWithWipeData':True,'apkSha256':expected,'testStarted':False,'exitCode':1, 'pressureBeforeBoot':{k:Path('/proc/pressure',k).read_text().strip() for k in ['cpu','memory','io']}}
 log=(folder/'emulator.log').open('w');process=None
 try:
  devices=subprocess.check_output(['adb','devices'],text=True)
  if serial in devices:raise RuntimeError('Dedicated serial already in use')
  process=subprocess.Popen(['emulator','-avd','securemesh_mass_launch_actions','-port','5586',
   '-no-window','-no-audio','-no-snapshot','-wipe-data','-writable-system','-memory','1536','-cores','2',
   '-gpu','swiftshader_indirect'],stdout=log,stderr=subprocess.STDOUT,start_new_session=True)
  adb('wait-for-device',timeout=60)
  deadline=time.monotonic()+240
  while time.monotonic()<deadline:
   if process.poll() is not None:raise RuntimeError('Dedicated emulator exited before boot')
   if adb('shell','getprop','sys.boot_completed').strip()=='1':break
   time.sleep(2)
  else:raise TimeoutError('Dedicated emulator boot deadline')
  assert adb('shell','getprop','ro.kernel.qemu').strip()=='1'
  assert adb('emu','avd','name').splitlines()[0]=='securemesh_mass_launch_actions'
  with (folder/'prepare.log').open('w') as prepare:
   subprocess.run(['bash','tests/android/prepare-emulator.sh','28'],stdout=prepare,stderr=subprocess.STDOUT,check=True)
  receipt['bootId']=adb('shell','cat','/proc/sys/kernel/random/boot_id').strip()
  receipt['testStarted']=True
  with (folder/'test.log').open('w') as output:
   test=subprocess.run(['.local/venv/bin/python','-u','tests/android/cold_unlock.py','--port','51911',
    '--expected-apk-sha256',expected,'--output',str(folder)],stdout=output,stderr=subprocess.STDOUT)
  receipt['exitCode']=test.returncode
 except Exception as error:
  receipt['infrastructureError']=type(error).__name__
  receipt['infrastructureErrorMessage']=str(error)[:300]
 finally:
  if process is not None and process.poll() is None:
   try:
    if adb('emu','avd','name').splitlines()[0]=='securemesh_mass_launch_actions':adb('emu','kill')
   except (subprocess.SubprocessError,IndexError):
    pass
   try:process.wait(timeout=20)
   except subprocess.TimeoutExpired:
    os.killpg(process.pid,signal.SIGTERM)
    process.wait(timeout=20)
  if process is not None:
   receipt['emulatorExitCode']=process.returncode
   deadline=time.monotonic()+15
   while serial in subprocess.check_output(['adb','devices'],text=True):
    if time.monotonic()>=deadline:
     receipt['cleanupError']='Dedicated ADB transport remained after emulator exit'
     receipt['exitCode']=1
     break
    time.sleep(.25)
  receipt['pressureAfterRun']={k:Path('/proc/pressure',k).read_text().strip() for k in ['cpu','memory','io']}
  log.close()
  (folder/'orchestration.json').write_text(json.dumps(receipt,indent=2)+'\n')
  results.append(receipt)
  print(json.dumps(receipt),flush=True)
(base/'series.json').write_text(json.dumps(results,indent=2)+'\n')
raise SystemExit(0 if all(row['exitCode']==0 for row in results) else 1)
