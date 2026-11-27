"""Save a browser extraction without sending conversation text through the model."""
import argparse
import hashlib
import json
from pathlib import Path


def unwrap(value):
    if isinstance(value, dict):
        if value.get('schema') == 'chatgpt-share-export-v1':
            return value
        for block in value.get('content', []):
            if block.get('type') == 'text':
                try:
                    return unwrap(block['text'])
                except (ValueError, json.JSONDecodeError):
                    pass
    if isinstance(value, str):
        text = value.strip()
        if '```json\n' in text:
            text = text.split('```json\n', 1)[1].rsplit('\n```', 1)[0]
        return unwrap(json.loads(text))
    raise ValueError('No chatgpt-share-export-v1 extraction found')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--input', required=True, type=Path)
    parser.add_argument('--output', required=True, type=Path)
    parser.add_argument('--overwrite', action='store_true')
    args = parser.parse_args()
    data = unwrap(args.input.read_text(encoding='utf-8-sig'))
    messages = data['messages']
    counts = {'user': 0, 'assistant': 0, 'commentary': 0}
    sections = []
    ids = set()
    for message in messages:
        if message['id'] in ids:
            raise ValueError('Duplicate message id')
        ids.add(message['id'])
        role, channel, text = message['role'], message['channel'], message['text']
        if role not in ('user', 'assistant') or channel not in (None, 'final', 'commentary') or not isinstance(text, str) or not text:
            raise ValueError('Invalid selected message')
        kind = 'user' if role == 'user' else ('commentary' if channel == 'commentary' else 'assistant')
        counts[kind] += 1
        label = {'user': '用户', 'assistant': 'ChatGPT', 'commentary': 'ChatGPT（过程消息）'}[kind]
        sections.append('## ' + label + '\n\n' + text)
    if counts != data['counts'] or not counts['user'] or not counts['assistant']:
        raise ValueError('Message counts do not match extraction')
    markdown = '# ' + data['title'] + '\n\n来源：' + data['source'] + '\n\n---\n\n' + '\n\n---\n\n'.join(sections) + '\n'
    args.output.parent.mkdir(parents=True, exist_ok=True)
    with args.output.open('w' if args.overwrite else 'x', encoding='utf-8', newline='') as stream:
        stream.write(markdown)
    raw = args.output.read_bytes()
    if raw != markdown.encode('utf-8'):
        raise ValueError('Written file differs from extraction')
    print(json.dumps({'path': str(args.output.resolve()), 'messages': len(messages), 'counts': counts, 'characters': len(markdown), 'sha256': hashlib.sha256(raw).hexdigest(), 'verified': True}, ensure_ascii=True))


if __name__ == '__main__':
    main()
