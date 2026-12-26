"""A successful Go process is insufficient when the required test skipped."""
import json
import sys

def verify(lines):
    target = 'TestPlatformUsersSchemathesis'
    events = [json.loads(line) for line in lines if line.strip()]
    results = [event['Action'] for event in events if event.get('Test') == target and event.get('Action') in {'pass', 'fail', 'skip'}]
    if results != ['pass']:
        raise ValueError('required stateful Schemathesis contract did not execute and pass exactly once')

if __name__ == '__main__':
    with open(sys.argv[1]) as stream:
        verify(stream)
