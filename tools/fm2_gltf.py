"""fm2_gltf.py: a small glTF 2.0 writer for the FM2 imports (fm2_track.py, fm2_car.py): one .gltf, one .bin, PNG images
in <name>_tex beside them (the layout of our FM3 scenes in out\\world and out\\cars). Python + numpy (+ PIL for PNGs)."""
import json
import os

import numpy as np


class Gltf:
    def __init__(self):
        self.j = {'asset': {'version': '2.0', 'generator': 'frame-ir fm2 import'}, 'scene': 0,
                  'scenes': [{'nodes': []}], 'nodes': [], 'meshes': [], 'materials': [], 'accessors': [],
                  'bufferViews': [], 'images': [], 'textures': [], 'samplers': [
                      {'magFilter': 9729, 'minFilter': 9987, 'wrapS': 10497, 'wrapT': 10497}]}
        self.bin = bytearray()
        self.images = {}

    def _view(self, data, target=None):
        while len(self.bin) % 4:
            self.bin.append(0)
        v = {'buffer': 0, 'byteOffset': len(self.bin), 'byteLength': len(data)}
        if target:
            v['target'] = target
        self.bin += data
        self.j['bufferViews'].append(v)
        return len(self.j['bufferViews']) - 1

    def accessor(self, a, kind):
        a = np.ascontiguousarray(a)
        if kind == 'index':
            a = a.astype(np.uint32).ravel()
            acc = {'bufferView': self._view(a.tobytes(), 34963), 'componentType': 5125, 'count': int(a.size),
                   'type': 'SCALAR'}
        else:
            a = a.astype(np.float32)
            acc = {'bufferView': self._view(a.tobytes(), 34962), 'componentType': 5126, 'count': int(len(a)),
                   'type': {1: 'SCALAR', 2: 'VEC2', 3: 'VEC3', 4: 'VEC4'}[a.shape[1]]}
            if kind == 'position':
                acc['min'] = a.min(0).tolist()
                acc['max'] = a.max(0).tolist()
        self.j['accessors'].append(acc)
        return len(self.j['accessors']) - 1

    def image(self, key, uri):
        """Texture index for an image file (relative uri), made once per key."""
        if key not in self.images:
            self.j['images'].append({'uri': uri})
            self.j['textures'].append({'source': len(self.j['images']) - 1, 'sampler': 0})
            self.images[key] = len(self.j['textures']) - 1
        return self.images[key]

    def material(self, name, colour=(1, 1, 1, 1), texture=None, alpha=None, double=False, metallic=0.0, rough=0.8,
                 lightmap=None, extras=None):
        """lightmap: a texture index, written as occlusionTexture on TEXCOORD_1 (our FM3 scenes' convention: the viewer's
        --lit draws it with fm3_baked, albedo x lerp(DarkColor, LightColor, lightmap) from <scene>_track.json)."""
        m = {'name': name, 'pbrMetallicRoughness': {'baseColorFactor': [float(c) for c in colour],
                                                    'metallicFactor': metallic, 'roughnessFactor': rough}}
        if texture is not None:
            m['pbrMetallicRoughness']['baseColorTexture'] = {'index': texture}
        if alpha == 'MASK':
            m['alphaMode'] = 'MASK'
            m['alphaCutoff'] = 0.5
        elif alpha == 'BLEND':
            m['alphaMode'] = 'BLEND'
        if double:
            m['doubleSided'] = True
        if lightmap is not None:
            m['occlusionTexture'] = {'index': lightmap, 'texCoord': 1}
        if extras:
            m['extras'] = extras
        self.j['materials'].append(m)
        return len(self.j['materials']) - 1

    def mesh(self, name, prims, matrix=None, parent=None):
        """prims: [(P, N or None, UV or None, T, material[, UV1 or None])]. Adds a node (under parent, or the scene); its
        index."""
        out = []
        for pr in prims:
            P, N, UV, T, mat = pr[:5]
            UV1 = pr[5] if len(pr) > 5 else None
            attr = {'POSITION': self.accessor(P, 'position')}
            if N is not None:
                attr['NORMAL'] = self.accessor(N, 'normal')
            if UV is not None:
                attr['TEXCOORD_0'] = self.accessor(UV, 'uv')
            if UV1 is not None:
                attr['TEXCOORD_1'] = self.accessor(UV1, 'uv')
            out.append({'attributes': attr, 'indices': self.accessor(T, 'index'), 'material': mat, 'mode': 4})
        self.j['meshes'].append({'name': name, 'primitives': out})
        node = {'name': name, 'mesh': len(self.j['meshes']) - 1}
        if matrix is not None:
            node['matrix'] = [float(x) for x in np.asarray(matrix).T.ravel()]
        return self.node(node, parent)

    def node(self, node, parent=None):
        self.j['nodes'].append(node)
        i = len(self.j['nodes']) - 1
        if parent is None:
            self.j['scenes'][0]['nodes'].append(i)
        else:
            self.j['nodes'][parent].setdefault('children', []).append(i)
        return i

    def save(self, path):
        base = os.path.splitext(os.path.basename(path))[0]
        self.j['buffers'] = [{'byteLength': len(self.bin), 'uri': base + '.bin'}]
        if not self.j['images']:
            for k in ('images', 'textures', 'samplers'):
                self.j.pop(k)
        with open(os.path.splitext(path)[0] + '.bin', 'wb') as f:
            f.write(self.bin)
        with open(path, 'w', newline='\n') as f:
            json.dump(self.j, f, indent=1)


def vertex_normals(P, T):
    """Area-weighted vertex normals of a triangle list."""
    n = np.cross(P[T[:, 1]] - P[T[:, 0]], P[T[:, 2]] - P[T[:, 0]])
    N = np.zeros_like(P, dtype=np.float64)
    for k in range(3):
        np.add.at(N, T[:, k], n)
    N /= np.maximum(np.linalg.norm(N, axis=1, keepdims=True), 1e-9)
    return N.astype(np.float32)
