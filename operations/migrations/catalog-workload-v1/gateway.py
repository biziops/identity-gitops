"""Authenticated discovery and short-lived invocation for preapproved workloads."""
import http.server
import json
import re
import urllib.request
import urllib.error
import uuid
from pathlib import Path

USER = 'http://supabase-identity-auth.supabase-identity.svc:9999/user'
CONTEXTS = 'http://supabase-identity-rest.supabase-identity.svc:3000/rpc/my_tenant_runtime_contexts'
DISCOVER = 'http://supabase-billing-rest-rw.supabase-billing.svc:3000/rpc/discover_workload_binding'
ISSUE = 'http://tenant-control-controller.tenant-infrastructure.svc/v1/invocation-tokens'
REQUEST = '/grants/request'


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None


def secret(key):
    value = Path('/run/authority', key).read_text().strip()
    if not value:
        raise RuntimeError('authority is unavailable')
    return value


def call(url, body, headers):
    req = urllib.request.Request(url, data=None if body is None else json.dumps(body).encode(),
                                 headers={'Content-Type': 'application/json', **headers})
    client = urllib.request.build_opener(urllib.request.ProxyHandler({}), NoRedirect())
    with client.open(req, timeout=8) as r:
        return json.loads(r.read(131072))


def request_grant(token, body):
    if not isinstance(body, dict) or set(body) != {'toolRef', 'scopes'}:
        raise ValueError()
    tool, scopes = body['toolRef'], body['scopes']
    if not isinstance(tool, str) or not re.fullmatch(r'tool://[a-z0-9_-]+/[a-z0-9._/-]+', tool) or len(tool) > 512:
        raise ValueError()
    if not isinstance(scopes, list) or not 1 <= len(scopes) <= 16 or any(
            not isinstance(s, str) or not re.fullmatch(r'[a-z][a-z0-9:._/-]{0,127}', s)
            for s in scopes) or len(scopes) != len(set(scopes)):
        raise ValueError()
    if not token or len(token) > 16384 or not re.fullmatch(r'[A-Za-z0-9._~-]+',token):
        raise PermissionError()
    auth = {'Authorization': 'Bearer ' + token}
    user = call(USER, None, auth)
    uid = uuid.UUID(user['id'])
    rows = call(CONTEXTS, {}, auth)
    active = [x['tenant_ref'] for x in rows if x.get('is_active') is True]
    if uid.int == 0 or len(active) != 1:
        raise PermissionError()
    matches = call(DISCOVER, {'p_tenant':active[0],'p_subject':str(uid),'p_tool_ref':tool},
                   {'Authorization':'Bearer ' + secret('binding')})
    if not isinstance(matches,list) or len(matches) != 1:
        raise PermissionError()
    binding = matches[0]['binding_ref']
    if not re.fullmatch('collaboration://[a-f0-9]{32}',binding):
        raise PermissionError()
    # The signer verifies the same user token again. It must independently
    # authorize this exact binding, audience, tool and requested scopes.
    result = call(ISSUE, {'subjectToken':token,'bindingRef':binding,'toolRef':tool,'scopes':scopes},
                  {'X-Tenant-Caller':'tenant','X-Tenant-Service-Token':secret('service')})
    if result.get('scopes') != scopes or not 1 <= result['expiresIn'] <= 300 or not result['accessToken']:
        raise PermissionError()
    return dict(bindingRef=binding, accessToken=result['accessToken'], expiresIn=result['expiresIn'], scopes=scopes)


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def setup(self):
        super().setup()
        self.connection.settimeout(12)

    def reply(self, status, obj):
        payload = json.dumps(obj).encode()
        self.send_response(status)
        self.send_header('Cache-Control', 'private, no-store')
        self.send_header('Content-Type', 'application/json')
        self.send_header('Content-Length', str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def do_GET(self):
        if self.path == '/readyz' and all(Path('/run/authority', k).is_file() for k in ('binding','service')):
            return self.reply(200, {'status':'ok'})
        self.reply(404, {})

    def do_POST(self):
        if self.path != REQUEST:
            return self.reply(404, {})
        if len(self.headers.get_all('Authorization', [])) != 1 or not self.headers['Authorization'].startswith('Bearer '):
            return self.reply(401, {'error':'authentication_required'})
        try:
            n = int(self.headers.get('Content-Length','0'))
            if not 1 <= n <= 8192 or self.headers.get_content_type() != 'application/json' or 'Transfer-Encoding' in self.headers:
                raise ValueError()
            response = request_grant(self.headers['Authorization'][7:], json.loads(self.rfile.read(n)))
        except urllib.error.HTTPError as e:
            if e.code in (401,403):
                return self.reply(403, {'error':'grant_denied'})
            return self.reply(503, {'error':'authority_unavailable'})
        except PermissionError:
            return self.reply(403, {'error':'grant_denied'})
        except ValueError:
            return self.reply(400, {'error':'invalid_request'})
        except Exception:
            return self.reply(503, {'error':'authority_unavailable'})
        self.reply(200, response)


if __name__ == '__main__':
    http.server.ThreadingHTTPServer(('0.0.0.0', 8080), Handler).serve_forever()
