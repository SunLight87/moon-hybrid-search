"""Optional, isolated model tooling. Run from repository root."""
from pathlib import Path
import hashlib
import json
import sys
import os
import zipfile
import csv
import io
import urllib.request

CACHE = Path('_build/assets')
# Official Apache-2.0 upstream ONNX is the default, with historical evaluation
# backend retained as an explicit local-only reproduction option.
HISTORICAL = os.getenv('MOON_HYBRID_EMBEDDING') == 'historical-xenova'
MODEL = ('Xenova/' if HISTORICAL else 'sentence-transformers/') + 'paraphrase-multilingual-MiniLM-L12-v2'
REV = '2c4055b12046f11709e9df2c122e59ffbdc2f900' if HISTORICAL else 'e8f8c211226b894fcb81acc59f3b34ba3efd5f42'
BASE = f'https://huggingface.co/{MODEL}/resolve/{REV}/'
IDENTITY = f'{MODEL}@{REV}/' + ('quantized-mean-128' if HISTORICAL else 'quint8-avx2-mean-128')
TOKENIZER_SHA = 'b60b6b43406a48bf3638526314f3d232d97058bc93472ff2de930d43686fa441' if HISTORICAL else '2c3387be76557bd40970cec13153b3bbf80407865484b209e655e5e4729076b8'
ONNX_PATH = 'onnx/model_quantized.onnx' if HISTORICAL else 'onnx/model_quint8_avx2.onnx'
ONNX_SHA = '66fc00f5f29afcaff34092e1bdd20008ca3918265a82fb9695a551e510cc4ebc' if HISTORICAL else '98a01d88b7de996cdea58c32ca71208c09968d143798814b2ea09d3439dc334f'
SCI = 'https://public.ukp.informatik.tu-darmstadt.de/thakur/BEIR/datasets/scifact.zip'


def asset(url, digest):
    CACHE.mkdir(parents=True, exist_ok=True)
    path = CACHE / (((REV[:8] + '-') if url.startswith(BASE) else '') + url.split('/')[-1])
    if not path.exists():
        tmp = path.with_suffix('.part')
        with urllib.request.urlopen(url, timeout=180) as src, tmp.open('wb') as dst:
            while block := src.read(1024 * 1024):
                dst.write(block)
        if hashlib.sha256(tmp.read_bytes()).hexdigest() != digest:
            raise ValueError(f'Unexpected download: {path}')
        tmp.replace(path)
    if hashlib.sha256(path.read_bytes()).hexdigest() != digest:
        raise ValueError(f'Corrupt cache: {path}')
    return path


class Encoder:
    def __init__(self):
        import onnxruntime as ort
        from tokenizers import Tokenizer
        self.tok = Tokenizer.from_file(str(asset(BASE + 'tokenizer.json', TOKENIZER_SHA)))
        self.tok.enable_truncation(max_length=128)
        self.tok.enable_padding(pad_id=1, pad_token='<pad>')
        options = ort.SessionOptions()
        options.intra_op_num_threads = 6
        self.session = ort.InferenceSession(str(asset(BASE + ONNX_PATH, ONNX_SHA)), options, providers=['CPUExecutionProvider'])

    def encode(self, texts):
        import numpy as np
        batch = self.tok.encode_batch(texts)
        ids = np.array([e.ids for e in batch], dtype=np.int64)
        mask = np.array([e.attention_mask for e in batch], dtype=np.int64)
        inputs = {'input_ids': ids, 'attention_mask': mask, 'token_type_ids': np.zeros_like(ids)}
        states = self.session.run(None, {i.name: inputs[i.name] for i in self.session.get_inputs()})[0]
        pooled = (states * mask[..., None]).sum(1) / mask.sum(1, keepdims=True)
        return (pooled / np.linalg.norm(pooled, axis=1, keepdims=True)).round(7).tolist()


def scifact():
    archive = asset(SCI, '536e14446a0ba56ed1398ab1055f39fe852686ecad24a6306c80c490fa8e0165')
    with zipfile.ZipFile(archive) as z:
        def rows(name):
            return (json.loads(line) for line in z.open('scifact/' + name + '.jsonl'))
        docs = [{'id': d['_id'], 'text': (d['title'] + ' ' + d['text']).strip()} for d in rows('corpus')]
        qrels = {}
        with z.open('scifact/qrels/test.tsv') as stream:
            for q, doc, grade in list(csv.reader(io.TextIOWrapper(stream), delimiter='\t'))[1:]:
                if int(grade) > 0:
                    qrels.setdefault(q, []).append(doc)
        queries = [{'id': q['_id'], 'text': q['text'], 'relevant': qrels[q['_id']]}
                   for q in rows('queries') if q['_id'] in qrels]
        assert len(docs) == 5183 and len(queries) == 300
        return {'documents': docs, 'queries': queries}


if __name__ == '__main__':
    encoder = Encoder()
    for name in sys.argv[1:] or ['demo']:
        data = scifact() if name == 'scifact' else json.loads(Path(f'eval/{name}.json').read_text('utf8'))
        data['model'] = IDENTITY
        for group in ['documents', 'queries']:
            rows = data[group]
            for i in range(0, len(rows), 16):
                batch = rows[i:i+16]
                for row, vec in zip(batch, encoder.encode([r['text'] for r in batch]), strict=True):
                    row['vector'] = vec
                if i % 512 == 0:
                    print(name, group, i, len(rows), flush=True)
        out = Path('web/demo.json') if name == 'demo' else CACHE / f'{name}.json'
        out.write_text(json.dumps(data, ensure_ascii=False, separators=(',', ':')) + '\n', 'utf8')
