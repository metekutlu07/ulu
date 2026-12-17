import contextlib
import json
import os
import re
import sys
from pathlib import Path
from collections import OrderedDict

protocol = sys.stdout
base = Path.home() / 'ulu-voice'
os.environ['ONNX_PROVIDER'] = 'CPUExecutionProvider'

# Turkish vowels are kept distinct from English "meat" and "cut".
# This only changes the spoken phonemes, never the displayed message.
NAME_PHONEMES = {'mete': 'mɛˈtɛ', 'kutlu': 'kutˈlu'}
NAME_PATTERN = re.compile(r'\b(Mete|Kutlu)\b', re.IGNORECASE)

def with_names(text, tokenizer):
    pieces = NAME_PATTERN.split(text)
    result = []
    for i, piece in enumerate(pieces):
        if i % 2:
            result.append(NAME_PHONEMES[piece.lower()])
        elif piece.strip():
            # Keep punctuation adjacent to the name, including comma pauses.
            if all(ch in '.,!?;:—–- \t\n' for ch in piece):
                result.append(piece.strip())
            else:
                result.append(tokenizer.phonemize(piece, lang='en-us'))
    return ' '.join(x for x in result if x)

def trim_edges(samples, rate, np):
    # Remove only excess boundary silence while keeping short natural pauses.
    audio = np.asarray(samples).reshape(-1)
    above = np.flatnonzero(np.abs(audio) > 0.004)
    if above.size:
        start = max(0, int(above[0]) - int(0.06 * rate))
        end = min(len(audio), int(above[-1]) + int(0.16 * rate) + 1)
        if end > start:
            return audio[start:end]
    return audio

def reply(value):
    print(json.dumps(value), file=protocol, flush=True)

try:
    with contextlib.redirect_stdout(sys.stderr):
        import numpy as np
        import soundfile as sf
        from kokoro_onnx import Kokoro
        from kokoro_onnx.tokenizer import Tokenizer
        kokoro = Kokoro(str(base / 'kokoro-v1.0.onnx'), str(base / 'voices-v1.0.bin'))
        tokenizer = Tokenizer()
except Exception as exc:
    reply({'error': 'Could not load Kokoro: ' + str(exc)})
    sys.exit(1)

# Small in-memory LRU of exact short utterances, with voice and punctuation intact.
# No canned responses, disk cache, or alteration of generated wording.
cache = OrderedDict()
CACHE_LIMIT = 32
MAX_CACHE_CHARS = 100

def synthesize(text, voice):
    if voice not in ('am_michael', 'af_bella'):
        raise ValueError('Unsupported voice')
    key = (voice, text)
    if key in cache:
        cache.move_to_end(key)
        return cache[key]
    if NAME_PATTERN.search(text):
        audio, rate = kokoro.create(with_names(text, tokenizer), voice=voice, speed=1.05, is_phonemes=True)
    else:
        audio, rate = kokoro.create(text, voice=voice, speed=1.05, lang='en-us')
    result = (trim_edges(audio, rate, np).copy(), rate)
    if len(text) <= MAX_CACHE_CHARS:
        cache[key] = result
        while len(cache) > CACHE_LIMIT:
            cache.popitem(last=False)
    return result

for line in sys.stdin:
    try:
        req = json.loads(line)
        if req.get('warm'):
            with contextlib.redirect_stdout(sys.stderr):
                synthesize('Hello.', req.get('voice', 'am_michael'))
            reply({'ok': True})
            continue
        with contextlib.redirect_stdout(sys.stderr):
            text = req['text']
            voice = req.get('voice', 'am_michael')
            cache_hit = (voice, text) in cache
            audio, rate = synthesize(text, voice)
            sf.write(req['path'], audio, rate)
        reply({'ok': True, 'cache_hit': cache_hit})
    except Exception as exc:
        reply({'error': str(exc)})
