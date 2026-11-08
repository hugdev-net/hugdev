"""Render the same reviewed templates used by all three scenario installers."""
import ipaddress
import os
from pathlib import Path
import re
import shlex
import sys

e = os.environ
scenario = e['SCENARIO']
count = {'standalone': 1, 'dual-master': 2, 'three-node-ha': 3}[scenario]
ids = 'ABC'[:count]
node = e['NODE_ID']
assert node in ids, 'NODE_ID is invalid for this scenario'
ips = [str(ipaddress.IPv4Address(e['IP_' + n])) for n in ids]
assert len(set(ips)) == count, 'Each node must have a distinct IP'
if count > 1:
    assert all(ipaddress.ip_address(ip).is_private and not ipaddress.ip_address(ip).is_loopback for ip in ips), 'Use private network addresses'
for key in ('INSTALL_DIR', 'CONF_DIR', 'DATA_DIR', 'LOG_DIR', 'JAVA_HOME'):
    assert re.fullmatch(r'/[A-Za-z0-9_./-]+', e[key]) and '..' not in Path(e[key]).parts, f'Unsafe path: {key}'
    assert e[key] not in ('/', '/etc', '/opt', '/usr', '/var', '/data', '/tmp'), f'Use a dedicated directory: {key}'
dirs = [Path(e[k]) for k in ('INSTALL_DIR', 'CONF_DIR', 'DATA_DIR', 'LOG_DIR')]
assert len(set(dirs)) == 4, 'Directories must differ'
assert not (dirs[0] in dirs[2].parents or dirs[2] in dirs[0].parents), 'Separate installation and data'
for key in ('BROKER_HEAP', 'BROKER_DIRECT', 'NAMESRV_HEAP', 'CONTROLLER_HEAP'):
    assert re.fullmatch(r'[1-9][0-9]*[mg]', e[key]), f'Use e.g. 4g or 512m: {key}'
for key in ('RETENTION_HOURS', 'START_TIMEOUT', 'STOP_TIMEOUT'):
    assert e[key].isdigit() and int(e[key]) > 0, f'Invalid {key}'
assert e['NETWORK_ISOLATION_CONFIRMED'] in ('yes', 'no')
ip = ips[ids.index(node)]
if sys.argv[1:] == ['--check']:
    print('Configuration checks passed')
    sys.exit()
if sys.argv[1:] == ['--ip']:
    print(ip)
    sys.exit()
out = Path(sys.argv[1])
values = dict(e)
values.update(NODE_IP=ip, BROKER_NAME='broker-ha' if count == 3 else 'broker-' + node.lower(),
              NAMESRV_ADDR=';'.join(f'{x}:9876' for x in ips),
              CONTROLLER_ADDR=';'.join(f'{x}:9878' for x in ips),
              CONTROLLER_PEERS=';'.join(f'n{i}-{x}:9878' for i, x in enumerate(ips)),
              CONTROLLER_ID=f'n{ids.index(node)}',
              HA_IP=ip if count == 3 else '127.0.0.1')
template_dir = Path(__file__).resolve().parent.parent / scenario / 'conf'
for src in template_dir.glob('*.template'):
    rendered = re.sub(r'@([A-Z_]+)@', lambda m: values[m[1]], src.read_text(encoding='utf-8'))
    with (out / src.name[:-len('.template')]).open('w', encoding='utf-8', newline='\n') as stream:
        stream.write(rendered)
keys = ('SCENARIO', 'NODE_ID', 'JAVA_HOME', 'MQ_HOME', 'DATA_DIR', 'LOG_DIR', 'RUN_DIR', 'RUN_USER',
        'BROKER_HEAP', 'BROKER_DIRECT', 'NAMESRV_HEAP', 'CONTROLLER_HEAP',
        'NETWORK_ISOLATION_CONFIRMED', 'START_TIMEOUT', 'STOP_TIMEOUT')
runtime = ''.join(f'{k}={shlex.quote(e[k])}\n' for k in keys)
runtime += f'NODE_IP={shlex.quote(ip)}\n'
with (out / 'runtime.env').open('w', encoding='utf-8', newline='\n') as stream:
    stream.write(runtime)
