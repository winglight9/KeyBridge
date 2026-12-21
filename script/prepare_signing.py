"""Create a project-local signing identity. Does not install a global trust root."""
from pathlib import Path
import os
import secrets
import shlex
import subprocess
import sys

root=Path(sys.argv[1]).resolve()
directory=root/'work/signing'
directory.mkdir(parents=True,exist_ok=True,mode=0o700)
os.chmod(directory,0o700)
password_file=directory/'password'
if not password_file.exists():
    password_file.write_text(secrets.token_hex(32)); os.chmod(password_file,0o600)
password=password_file.read_text().strip()
keychain=directory/'development.keychain-db'
def run(args):
    result=subprocess.run(args,stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True)
    if result.returncode:
        raise RuntimeError(result.stderr.strip() or f'Command failed: {args[0]}')
    return result.stdout
def quote_security(value):
    if any(ch in value for ch in ('\n','\r','\0')):
        raise ValueError('Control characters are not allowed in security command arguments')
    return '"'+value.replace('\\','\\\\').replace('"','\\"')+'"'
def run_security(args):
    # Pass subcommands over stdin so keychain and PKCS#12 passwords never appear in process argv.
    command=' '.join(quote_security(arg) for arg in args)+'\n'
    result=subprocess.run(['/usr/bin/security','-i'],input=command,stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True)
    if result.returncode:
        raise RuntimeError(result.stderr.strip() or f'Command failed: security {args[0]}')
    return result.stdout
private_key=directory/'private.pem'
identity_p12=directory/'identity.p12'
tmp_keychain=directory/'development.tmp.keychain-db'
if not keychain.exists():
    config=directory/'certificate.cnf'
    config.write_text('[req]\nprompt=no\ndistinguished_name=dn\nx509_extensions=ext\n[dn]\nCN=KeyBridge Local Development\n[ext]\nbasicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=codeSigning\nsubjectKeyIdentifier=hash\n')
    try:
        if tmp_keychain.exists():
            tmp_keychain.unlink()
        run(['/usr/bin/openssl','req','-new','-newkey','rsa:2048','-nodes','-x509','-sha256','-days','3650','-config',str(config),'-keyout',str(private_key),'-out',str(directory/'certificate.pem')])
        os.chmod(private_key,0o600)
        run(['/usr/bin/openssl','pkcs12','-export','-inkey',str(private_key),'-in',str(directory/'certificate.pem'),'-out',str(identity_p12),'-passout','file:'+str(password_file)])
        os.chmod(identity_p12,0o600)
        original=shlex.split(run(['/usr/bin/security','list-keychains','-d','user']))
        try:
            run_security(['create-keychain','-p',password,str(tmp_keychain)])
            run_security(['unlock-keychain','-p',password,str(tmp_keychain)])
            run_security(['import',str(identity_p12),'-k',str(tmp_keychain),'-P',password,'-T','/usr/bin/codesign'])
            run_security(['set-key-partition-list','-S','apple-tool:,apple:,codesign:','-s','-k',password,str(tmp_keychain)])
            os.replace(tmp_keychain,keychain)
        finally:
            run(['/usr/bin/security','list-keychains','-d','user','-s',*original])
    except BaseException:
        if tmp_keychain.exists():
            tmp_keychain.unlink()
        raise
    finally:
        for secret in (private_key, identity_p12):
            if secret.exists():
                secret.unlink()
else:
    for secret in (private_key, identity_p12):
        if secret.exists():
            secret.unlink()
run_security(['unlock-keychain','-p',password,str(keychain)])
run(['/usr/bin/security','set-keychain-settings','-lut','21600',str(keychain)])
fingerprint=run(['/usr/bin/openssl','x509','-in',str(directory/'certificate.pem'),'-noout','-sha1','-fingerprint']).strip().split('=')[-1].replace(':','')
(directory/'identity.sha1').write_text(fingerprint)
if len(sys.argv) > 3 and sys.argv[2] == '--sign':
    original=shlex.split(run(['/usr/bin/security','list-keychains','-d','user']))
    try:
        run(['/usr/bin/security','list-keychains','-d','user','-s',*original,str(keychain)])
        run(['/usr/bin/codesign','--force','--sign',fingerprint,'--keychain',str(keychain),'--options','runtime','--timestamp=none','--entitlements',str(root/'Assets/KeyBridge.entitlements'),sys.argv[3]])
    finally:
        run(['/usr/bin/security','list-keychains','-d','user','-s',*original])
else:
    print(fingerprint)
