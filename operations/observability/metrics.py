"""Private operator-only HOT CHECK summary. The HTTP process never contacts PG."""
from http.server import BaseHTTPRequestHandler, HTTPServer
import json
import math
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time


ADDRESS = ('127.0.0.1', 9787)
SNAPSHOT = Path('/run/biziops-observability/events.json')
PROFILES = {'identity': 're8ch_identity', 'preferences': 're8ch_identity',
            'billing': 're8ch_billing', 'bifurcate': 're8ch_billing'}
STATES = ('accepted', 'restored', 'failed', 'pending', 'rejected', 'checking', 'recovery_failed')
FIELDS = {
    'read_success': 'Whether the last database read returned a recognized event.',
    'accepted': 'One for accepted or restored, zero for other known states.',
    'pending': 'One for checking or pending, zero for other known states.',
    'restored': 'One if the most recent event was a restoration.',
    'event_age_seconds': 'Age of the last recorded event, including failures.',
    'duration_seconds': 'Native chain duration for the most recent successful event if recorded.',
}


def read_profile(profile):
    # Input is restricted to a closed set, with no caller-provided SQL or connection strings.
    database = PROFILES[profile]
    sql = f"""
    BEGIN READ ONLY;
    SET LOCAL statement_timeout = '1500ms';
    SELECT json_build_array(outcome,
        floor(extract(epoch from statement_timestamp()-observed_at)),
        CASE WHEN outcome IN ('accepted','restored')
             AND jsonb_typeof(document #> '{{accepted,elapsed_ms}}')='number'
             THEN document #>> '{{accepted,elapsed_ms}}' END)
    FROM hotcheck.events WHERE component='{profile}' ORDER BY sequence DESC LIMIT 1;
    COMMIT;
    """
    result = subprocess.run(['/usr/bin/psql', '-XqAtw', '-v', 'ON_ERROR_STOP=1',
                             '-h', '/var/run/postgresql', '-d', database],
                            input=sql, capture_output=True, text=True, check=True, timeout=4)
    state, age, duration = json.loads(result.stdout)
    if state not in STATES or type(age) is not int or age < 0:
        raise ValueError('unknown event')
    summary = dict(read_success=1, accepted=int(state in ('accepted','restored')),
                   pending=int(state in ('checking','pending')), restored=int(state == 'restored'),
                   event_age_seconds=age)
    if duration is not None:
        seconds = float(duration)/1000
        if not math.isfinite(seconds) or seconds < 0:
            raise ValueError('invalid duration')
        summary['duration_seconds'] = seconds
    return summary


def collect():
    summaries = {}
    for profile in PROFILES:
        try:
            summaries[profile] = read_profile(profile)
        except (OSError, ValueError, TypeError, OverflowError, subprocess.SubprocessError):
            summaries[profile] = {'read_success': 0}
    return summaries


def write_snapshot(path):
    data = collect()
    with tempfile.NamedTemporaryFile(dir=path.parent, mode='w', delete=False) as tmp:
        json.dump(data, tmp, allow_nan=False)
        os.fchmod(tmp.fileno(), 0o640)
    os.replace(tmp.name, path)


def render(path):
    with path.open() as source:
        elapsed = time.time()-os.fstat(source.fileno()).st_mtime
        if not 0 <= elapsed < 120:
            raise ValueError('snapshot unavailable')
        data = json.load(source)
    lines = ['# HELP biziops_hotcheck_snapshot_age_seconds Age of the local snapshot.',
             '# TYPE biziops_hotcheck_snapshot_age_seconds gauge',
             f'biziops_hotcheck_snapshot_age_seconds {int(elapsed)}']
    for field, help_text in FIELDS.items():
        name = 'biziops_hotcheck_' + field
        lines.extend([f'# HELP {name} {help_text}', f'# TYPE {name} gauge'])
        for profile in PROFILES:
            summary = data[profile]
            if field not in summary:
                continue
            value = summary[field]
            if type(value) not in (int, float) or not math.isfinite(value) or value < 0:
                raise ValueError('invalid sample')
            if field == 'event_age_seconds':
                value += int(elapsed)
            lines.append(f'{name}{{component="{profile}"}} {value}')
    return ('\n'.join(lines)+'\n').encode()


class Handler(BaseHTTPRequestHandler):
    def setup(self):
        self.request.settimeout(3)
        super().setup()

    def log_message(self, *_):
        pass

    def do_GET(self):
        if self.path != '/metrics' or self.headers.get('Host') not in (
                'localhost:9787', '127.0.0.1:9787'):
            self.send_error(404)
            return
        try:
            body = render(SNAPSHOT)
        except (KeyError, TypeError, ValueError, OSError, OverflowError):
            self.send_error(503)
            return
        self.send_response(200)
        self.send_header('Cache-Control','no-store')
        self.send_header('Content-Type','text/plain; version=0.0.4; charset=utf-8')
        self.send_header('Content-Length',str(len(body)))
        self.end_headers()
        self.wfile.write(body)


if __name__ == '__main__':
    if sys.argv[1:] == ['snapshot']:
        write_snapshot(SNAPSHOT)
    elif sys.argv[1:] == ['serve']:
        HTTPServer(ADDRESS, Handler).serve_forever()
    else:
        raise SystemExit('expected snapshot or serve')
