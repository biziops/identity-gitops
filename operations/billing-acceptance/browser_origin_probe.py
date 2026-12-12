"""Public, credential-free browser-origin regression for Identity login routes."""
import json
import urllib.error
import urllib.request

ORIGIN='https://auth.re8ch.com'
BASE='https://db-rw.re8ch.com/auth/v1'


def verify(headers,preflight=False):
    normalized={k.lower():v for k,v in headers.items()}
    if normalized.get('access-control-allow-origin')!=ORIGIN or normalized.get('access-control-allow-credentials')!='true':
        raise ValueError('credentialed browser Origin is not admitted')
    if preflight:
        methods={x.strip().upper() for x in normalized.get('access-control-allow-methods','').split(',')}
        allowed={x.strip().lower() for x in normalized.get('access-control-allow-headers','').split(',')}
        if 'POST' not in methods or not {'authorization','apikey','content-type'}<=allowed:
            raise ValueError('login preflight is not admitted')


def run():
    checks={}
    for name,method,path,status in [('settings','GET','/settings',200),('login-preflight','OPTIONS','/token?grant_type=password',204),('unauthenticated-user','GET','/user',401)]:
        headers={'Origin':ORIGIN}
        if method=='OPTIONS':headers.update({'Access-Control-Request-Method':'POST','Access-Control-Request-Headers':'authorization,apikey,content-type'})
        req=urllib.request.Request(BASE+path,method=method,headers=headers)
        try:response=urllib.request.urlopen(req,timeout=30)
        except urllib.error.HTTPError as error:response=error
        if response.status not in ((200,204) if method=='OPTIONS' else (status,)):
            raise ValueError('unexpected Identity browser-route status')
        verify(response.headers,method=='OPTIONS');response.close();checks[name]=True
    return checks


if __name__=='__main__':print(json.dumps(run()))
