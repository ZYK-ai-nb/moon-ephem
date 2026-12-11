"""Check the project's binding; write mode additionally checks active Git author."""
from pathlib import Path
import argparse, re, subprocess

ROOT=Path(__file__).resolve().parents[1]
OWNER='ZYK-ai-nb'
REPOSITORY='https://github.com/ZYK-ai-nb/moon-ephem'


def main():
    if not __debug__:
        raise SystemExit("Run without -O. Identity checks require assertions.")
    parser=argparse.ArgumentParser();parser.add_argument('--for-write',action='store_true');args=parser.parse_args()
    metadata=(ROOT/'moon.mod').read_text(encoding='utf-8')
    assert re.search(r'^name\s*=\s*"ZYK-ai-nb/moon-ephem"',metadata,re.M),'wrong module'
    assert re.search(r'^repository\s*=\s*"'+REPOSITORY+r'"',metadata,re.M),'wrong repository metadata'
    def git(*arguments):
        return subprocess.run(['git','-C',str(ROOT),*arguments],capture_output=True,text=True,encoding='utf-8')
    if args.for_write and not (ROOT/'.git').exists():
        raise SystemExit("Write checks require the actual Git checkout.")
    if (ROOT/'.git').exists():
        remote=git('remote','get-url','origin')
        if remote.returncode==0:
            normalized=remote.stdout.strip().removesuffix('.git').replace('git@github.com:','https://github.com/')
            assert normalized==REPOSITORY,'wrong actual origin'
        elif args.for_write:raise SystemExit('origin must be bound before writing')
        if args.for_write:
            assert git('remote','get-url','--push','--all','origin').stdout.strip()==REPOSITORY+'.git','wrong push destination'
            assert git('config','user.name').stdout.strip()==OWNER,'wrong active Git author'
            assert git('config','user.email').stdout.strip()=='315433664+ZYK-ai-nb@users.noreply.github.com','wrong Git author email'
            for key in ('GIT_AUTHOR_IDENT', 'GIT_COMMITTER_IDENT'):
                assert git('var',key).stdout.startswith(OWNER+' <315433664+ZYK-ai-nb@users.noreply.github.com> '), key
        authors=git('log','--format=%an%x09%ae')
        if authors.returncode==0:
            assert set(authors.stdout.splitlines())=={OWNER+'\t315433664+ZYK-ai-nb@users.noreply.github.com'},'unexpected historical authors'
    print('Verified project identity: ZYK-ai-nb/moon-ephem')


if __name__=='__main__':main()
