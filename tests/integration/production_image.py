"""Run an immutable production image on a private Docker bridge with synthetic state; no SMTP requests."""
import base64
import contextlib
import http.client
import json
import os
import secrets
import subprocess
import sys
import time
import uuid

from readiness_recovery import POSTGRES


def docker(*args, env=None, data=None):
    return subprocess.run(["docker", *args], input=data, text=True, capture_output=True, check=True,
                          timeout=70, env=os.environ | (env or {})).stdout.strip()


def main():
    image = docker("image", "inspect", sys.argv[1], "--format", "{{.Id}}")
    tag = "cl-sm-fixture-" + secrets.token_hex(7)
    pw = secrets.token_urlsafe(24)
    with contextlib.ExitStack() as clean:
        network = docker("network", "create", tag)
        clean.callback(docker, "network", "rm", network)
        gateway = docker("network", "inspect", network, "--format", "{{(index .IPAM.Config 0).Gateway}}")
        volume = docker("volume", "create", tag)
        clean.callback(docker, "volume", "rm", volume)
        pg = docker("run", "-d", "--network", network, "--network-alias", "db",
                    "-e", "POSTGRES_PASSWORD", POSTGRES, env={"POSTGRES_PASSWORD":pw})
        clean.callback(docker, "rm", "-fv", pg)
        for _ in range(60):
            if subprocess.run(["docker","exec",pg,"pg_isready","-U","postgres"],capture_output=True).returncode == 0:
                break
            time.sleep(.25)
        else:
            raise TimeoutError("owned PostgreSQL unavailable")
        mount = f"type=volume,source={volume},target=/fixture"
        init = """set -eu
umask 077
mkdir /fixture/state
printf '%s' "$DB_SECRET" > /fixture/db
printf '%s' "$MAIL_SECRET" > /fixture/mail
chmod 0400 /fixture/db /fixture/mail
chown -R 1654:1654 /fixture
"""
        docker("run","--rm","-i","--network","none","--user","0:0","--mount",mount,
               "-e","DB_SECRET","-e","MAIL_SECRET","--entrypoint","/bin/sh",image,"-s",data=init,
               env={"DB_SECRET":f"Host=db;Database=postgres;Username=postgres;Password={pw}",
                    "MAIL_SECRET":"re_"+secrets.token_urlsafe(24)})
        def start(ref):
            api = docker("run","-d","--read-only","--tmpfs","/tmp:rw,noexec,nosuid",
                         "--cap-drop","ALL","--security-opt","no-new-privileges","--network",network,
                         "--mount",mount,"-p","127.0.0.1::8080","-e","AllowedHosts=api.securemesh.test",
                         "-e","PRODUCTION_APPROVED=false","-e","Passkeys__Origin=https://app.securemesh.test",
                         "-e","BrowserClientOrigin=https://app.securemesh.test","-e",f"Production__TrustedProxy={gateway}",
                         "-e","ConnectionStrings__DatabaseFile=/fixture/db","-e","VerificationEmail__Provider=Resend",
                         "-e","VerificationEmail__From=verification@securemesh.test","-e","VerificationEmail__ApiKeyFile=/fixture/mail",
                         "-e","StateDirectory=/fixture/state","-e","DataProtection__ApplicationDiscriminator=fixture.v1",ref)
            clean.callback(docker, "rm", "-fv", api)
            for _ in range(60):
                check = subprocess.run(["docker","exec",api,"/app/healthcheck"],capture_output=True)
                if check.returncode == 0:
                    break
                time.sleep(.35)
            else:
                raise AssertionError("image failed readiness")
            return api

        def sql(statement):
            return docker("exec",pg,"psql","-XAt","-v","ON_ERROR_STOP=1","-U","postgres","-c",statement)

        ledger = 'SELECT "MigrationId" FROM "__EFMigrationsHistory" ORDER BY 1'
        previous = sys.argv[2] if len(sys.argv) > 2 else None
        if previous:
            old = start(previous)
            before = sql(ledger).splitlines()
            assert len(before) == 33
            sql("INSERT INTO users(id,username,email,password_hash,display_name) VALUES (gen_random_uuid(),'upgrade_fixture','fixture@example.invalid','synthetic-disabled','Upgrade fixture')")
            docker("stop",old)
        api = start(image)
        if previous:
            after = sql(ledger).splitlines()
            assert after == before + ["202612020001_DeviceBoundRefresh","202612020002_AccountPasskeys",
                                     "202612020003_AccountNotices","202612020004_PasskeyBootstrap",
                                     "202612040001_DeviceReceipt","202612040002_CanonicalUsername"]
            assert sql("SELECT display_name FROM users WHERE username='upgrade_fixture'") == "Upgrade fixture"
        port = int(docker("port",api,"8080/tcp").rsplit(":",1)[1])
        def request(path, headers):
            conn = http.client.HTTPConnection("127.0.0.1",port,timeout=5)
            conn.request("GET",path,headers={"Host":"api.securemesh.test"} | headers)
            r = conn.getresponse()
            body = r.read()
            conn.close()
            return r.status,body
        assert request("/v1/users/me",{})[0] == 403
        assert request("/v1/users/me",{"X-Forwarded-Proto":"https","X-Forwarded-For":"192.0.2.1"})[0] == 401
        code, data = request("/health/live",{})
        assert code == 200 and json.loads(data) == {"status":"live","productionApproved":True}
        assert docker("exec",api,"printenv","ASPNETCORE_ENVIRONMENT") == "Production"
        assert docker("exec",api,"id","-u") == "1654"
        identity = str(uuid.uuid4())
        passphrase = secrets.token_urlsafe(32)
        def native(operation, **fields):
            return json.loads(docker("exec","-i",api,"/app/securemesh-crypto","/tmp/fixture-device.db",
                                     data=json.dumps(dict(op=operation,passphrase=passphrase,**fields))))
        public = native("init",identity=identity)["public_key"]
        package = native("keypackage")["keypackage"]
        reference = json.loads(docker("exec","-i",api,"/app/securemesh-crypto","--validate-keypackage",
                                      data=json.dumps(dict(keypackage=package,identity=identity,public_key=public))))
        assert len(base64.b64decode(reference["reference"],validate=True)) == 32
        if previous:
            docker("stop",api)
            start(previous)
            assert sql(ledger).splitlines() == after
            assert sql("SELECT display_name FROM users WHERE username='upgrade_fixture'") == "Upgrade fixture"
            print("PASS previous binary ready on the upgraded schema; synthetic account and 38 migration IDs retained")
        print(f"PASS {image}: read-only nonroot API, runtime-only database and mail secrets, migration, native MLS KeyPackage generated and validated, proxy/auth, healthcheck")



if __name__ == "__main__":
    main()
