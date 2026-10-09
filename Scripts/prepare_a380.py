#!/usr/bin/env python3
"""Prepare the shared static A380 airframe and Lufthansa paint.

Flattens scene transforms, retains per-primitive UVs/normals/PBR textures, removes
alternate blurred/slow fan-state meshes, and aligns these inspected assets to
AeroTrack's meter-scale +Y-up / -Z-nose convention. Originals are never modified.
"""
import argparse, hashlib, json, pathlib, re, shutil, struct, subprocess, tempfile
import numpy as np
ROOT = pathlib.Path(__file__).resolve().parents[1]
SOURCE = ROOT/'AssetSources/Models/A380'
OUT = SOURCE/'processed'
RUNTIME = ROOT/'AeroTrack/Runtime'
AIRFRAME = 'A380.usdz'
LUFTHANSA_PAINT = pathlib.Path('Liveries/A380/lufthansa')

class GLB:
    def __init__(self, path, *, allow_bind_pose=False, discard_animations=False):
        self.raw = path.read_bytes()
        magic, version, length = struct.unpack_from('<III', self.raw)
        if magic != 0x46546c67 or version != 2 or length != len(self.raw):
            raise ValueError('Expected a complete GLB 2.0')
        size, kind = struct.unpack_from('<II', self.raw, 12)
        self.doc = json.loads(self.raw[20:20+size])
        self.binary = memoryview(self.raw)[28+size:]
        d = self.doc
        if discard_animations:
            d.pop('animations', None)
        if d.get('extensionsRequired') or d.get('animations') or (d.get('skins') and not allow_bind_pose):
            raise ValueError('Inspect animated, skinned or compressed input before conversion')
        if d.get('skins'):
            self.check_bind_pose()
    def accessor(self, index):
        a = self.doc['accessors'][index]; v = self.doc['bufferViews'][a['bufferView']]
        if a.get('sparse') or a.get('normalized') or v.get('buffer',0) != 0:
            raise ValueError('Unsupported accessor')
        dtype = {5126:'<f4',5123:'<u2',5125:'<u4',5121:'u1'}[a['componentType']]
        width = {'VEC3':3,'VEC2':2,'SCALAR':1,'MAT4':16}[a['type']]; item = np.dtype(dtype).itemsize
        return np.ndarray((a['count'],width), dtype=dtype, buffer=self.binary,
            offset=v.get('byteOffset',0)+a.get('byteOffset',0),
            strides=(v.get('byteStride',width*item),item)).copy()
    @staticmethod
    def local_transform(node):
        if 'matrix' in node:
            return np.array(node['matrix']).reshape(4, 4).T
        x, y, z, w = node.get('rotation', [0, 0, 0, 1])
        rotation = np.array([
            [1 - 2*(y*y + z*z), 2*(x*y - z*w), 2*(x*z + y*w)],
            [2*(x*y + z*w), 1 - 2*(x*x + z*z), 2*(y*z - x*w)],
            [2*(x*z - y*w), 2*(y*z + x*w), 1 - 2*(x*x + y*y)],
        ])
        transform = np.eye(4)
        transform[:3, :3] = rotation @ np.diag(node.get('scale', [1, 1, 1]))
        transform[:3, 3] = node.get('translation', [0, 0, 0])
        return transform

    def scene_nodes(self):
        def visit(index, parent, names):
            node = self.doc['nodes'][index]
            names = [*names, node.get('name', '')]
            world = parent @ self.local_transform(node)
            yield index, node, world, names
            for child in node.get('children', []):
                yield from visit(child, world, names)

        for index in self.doc['scenes'][self.doc.get('scene', 0)]['nodes']:
            yield from visit(index, np.eye(4), [])

    def check_bind_pose(self):
        # At the bind pose each joint's skin transform equals the mesh's
        # world transform, so the ordinary static export preserves the pose.
        nodes = list(self.scene_nodes())
        transforms = {index: world for index, _, world, _ in nodes}
        for index, node, world, _ in nodes:
            if 'skin' not in node:
                continue
            skin = self.doc['skins'][node['skin']]
            joints = np.array([transforms[joint] for joint in skin['joints']])
            if 'inverseBindMatrices' in skin:
                inverse_bind = self.accessor(skin['inverseBindMatrices']).reshape(-1, 4, 4).transpose(0, 2, 1)
                joints = joints @ inverse_bind
            difference = np.linalg.inv(world) @ joints
            linear = np.allclose(difference[:, :3, :3], np.eye(3), atol=1e-5, rtol=0)
            primitives = self.doc['meshes'][node['mesh']]['primitives']
            positions = [self.doc['accessors'][prim['attributes']['POSITION']] for prim in primitives]
            size = max(np.max(np.subtract(accessor['max'], accessor['min'])) for accessor in positions)
            translation = np.allclose(difference[:, :3, 3], 0, atol=size * 1e-5, rtol=0)
            if not (linear and translation):
                raise ValueError(f'Skinned node {index} is outside its bind pose')

    def meshes(self, *, skip_lines=False):
        result=[]; self.omitted=[]; self.omitted_lines=0
        for index, node, world, names in self.scene_nodes():
            if 'mesh' in node:
                if any(re.search(r'prop\d+_(blurred|slow)',name) for name in names):
                    self.omitted.append(node.get('name',str(index)))
                else:
                    for prim in self.doc['meshes'][node['mesh']]['primitives']:
                        mode=prim.get('mode',4)
                        if skip_lines and mode==1:
                            self.omitted_lines+=self.doc['accessors'][prim['indices']]['count']//2
                            continue
                        if mode!=4 or not {'POSITION','NORMAL'}.issubset(prim['attributes']) or prim.get('targets'):
                            raise ValueError('Expected static triangles with position and normal')
                        a=prim['attributes'];p=self.accessor(a['POSITION']).astype(float);n=self.accessor(a['NORMAL']).astype(float)
                        p=p@world[:3,:3].T+world[:3,3];n=n@np.linalg.inv(world[:3,:3]);n/=np.maximum(np.linalg.norm(n,axis=1,keepdims=True),1e-12)
                        f=self.accessor(prim['indices']).reshape(-1,3)
                        if np.linalg.det(world[:3,:3])<0:f=f[:,[0,2,1]]
                        uv=self.accessor(a['TEXCOORD_0']) if 'TEXCOORD_0' in a else None
                        result.append(dict(name=node.get('name',str(index)),p=p,n=n,uv=uv,f=f,material=prim['material']))
        return result

def vectors(array):
    return ', '.join('('+', '.join(f'{float(v):.9g}' for v in row)+')' for row in array)

def material_usd(index,material,doc,image_names):
    base=f'/Aircraft/Materials/M{index}'
    pbr=material['pbrMetallicRoughness']
    alpha=material.get('alphaMode','OPAQUE')
    # USD Preview Surface uses the core metallic/roughness values when the
    # source also supplies the optional glTF specular extension.
    if alpha not in ('OPAQUE','BLEND') or set(material.get('extensions',{}))-{'KHR_materials_specular'}:
        raise ValueError('Inspect unsupported material features')
    lines=[f'  def Material "M{index}" {{',f'   token outputs:surface.connect = <{base}/PBR.outputs:surface>',
        '   def Shader "UV" {','    uniform token info:id = "UsdPrimvarReader_float2"','    string inputs:varname = "st"','    float2 outputs:result','   }']
    shaders=[]
    def texture(info,name,scale,color_space,bias=None):
        if info.get('texCoord',0)!=0 or info.get('extensions'):raise ValueError('Inspect UV selection/transform')
        tex=doc['textures'][info['index']];sampler=doc['samplers'][tex['sampler']]
        wrap={10497:'repeat',33071:'clamp',33648:'mirror'}
        shaders.extend([f'   def Shader "{name}" {{','    uniform token info:id = "UsdUVTexture"',
            f'    asset inputs:file = @{image_names[tex["source"]]}@',
            f'    token inputs:sourceColorSpace = "{color_space}"',
            f'    float2 inputs:st.connect = <{base}/UV.outputs:result>',
            f'    token inputs:wrapS = "{wrap[sampler.get("wrapS",10497)]}"',
            f'    token inputs:wrapT = "{wrap[sampler.get("wrapT",10497)]}"',
            '    float4 inputs:scale = ('+', '.join(str(float(x)) for x in scale)+')'])
        if bias is not None:
            shaders.append('    float4 inputs:bias = ('+', '.join(str(float(x)) for x in bias)+')')
        shaders.extend(['    float3 outputs:rgb','    float outputs:g','    float outputs:b','    float outputs:a','   }'])
        return f'{base}/{name}'
    color=pbr.get('baseColorFactor',[1,1,1,1]);metal=pbr.get('metallicFactor',1);rough=pbr.get('roughnessFactor',1)
    lines.extend(['   def Shader "PBR" {','    uniform token info:id = "UsdPreviewSurface"','    token outputs:surface'])
    if 'baseColorTexture' in pbr:
        path=texture(pbr['baseColorTexture'],'BaseColor',color,'sRGB')
        lines.append(f'    color3f inputs:diffuseColor.connect = <{path}.outputs:rgb>')
        if alpha=='BLEND':lines.append(f'    float inputs:opacity.connect = <{path}.outputs:a>')
    else:
        lines.append('    color3f inputs:diffuseColor = ('+', '.join(map(str,color[:3]))+')')
        if alpha=='BLEND':lines.append(f'    float inputs:opacity = {color[3]}')
    if 'metallicRoughnessTexture' in pbr:
        path=texture(pbr['metallicRoughnessTexture'],'MetalRough',[1,rough,metal,1],'raw')
        lines.extend([f'    float inputs:roughness.connect = <{path}.outputs:g>',f'    float inputs:metallic.connect = <{path}.outputs:b>'])
    else:lines.extend([f'    float inputs:roughness = {rough}',f'    float inputs:metallic = {metal}'])
    if 'normalTexture' in material:
        info=material['normalTexture']
        if info.get('scale',1)!=1:raise ValueError('Inspect non-default normal strength')
        path=texture(info,'Normal',[2,2,2,1],'raw',[-1,-1,-1,0])
        lines.append(f'    normal3f inputs:normal.connect = <{path}.outputs:rgb>')
    emission=material.get('emissiveFactor',[0,0,0])
    if any(emission):
        if 'emissiveTexture' in material:
            path=texture(material['emissiveTexture'],'Emission',emission+[1],'sRGB')
            lines.append(f'    color3f inputs:emissiveColor.connect = <{path}.outputs:rgb>')
        else:
            lines.append('    color3f inputs:emissiveColor = ('+', '.join(map(str,emission))+')')
    return '\n'.join(lines+['   }']+shaders+['  }'])

def write_texture(source, index, path, *, normalize_png=False, max_texture_size=None,
                  flip_normal=False, override=None):
    data = override
    if data is None:
        image = source.doc['images'][index]
        view = source.doc['bufferViews'][image['bufferView']]
        start = view.get('byteOffset', 0)
        data = source.binary[start:start + view['byteLength']]
    path.write_bytes(data)
    if path.suffix != '.png':
        return

    # SceneKit can map grayscale PNGs to R8Unorm_sRGB, which Metal rejects
    # in the iOS Simulator. Use 8-bit RGBA for non-RGB PNG inputs.
    resize = max_texture_size is not None and max(struct.unpack_from('>II', data, 16)) > max_texture_size
    if resize or flip_normal or (normalize_png and (data[24] != 8 or data[25] not in (2, 6))):
        resize_args = ['-resize', f'{max_texture_size}x{max_texture_size}>'] if resize else []
        # Flipping V reverses the tangent-space bitangent. Re-encode green
        # so the USD shader can use the standard normal decode scale/bias.
        normal_args = ['-channel', 'G', '-negate', '+channel'] if flip_normal else []
        subprocess.run(['magick', str(path), *resize_args, *normal_args, '-alpha', 'on',
                        '-depth', '8', '-strip', f'PNG32:{path}'], check=True)


def write_package(source,meshes,package,*,normalize_png=False,max_texture_size=None,texture_overrides=None):
    folder=package.parent
    folder.mkdir(parents=True,exist_ok=True)
    materials=source.doc['materials']
    used=sorted({mesh['material'] for mesh in meshes})
    normal_images={source.doc['textures'][materials[i]['normalTexture']['index']]['source']
                   for i in used if 'normalTexture' in materials[i]}
    images=[]
    for index,image in enumerate(source.doc.get('images',[])):
        ext={'image/png':'png','image/jpeg':'jpg'}[image['mimeType']]
        name=f'texture-{index}.{ext}'
        write_texture(source, index, folder / name, normalize_png=normalize_png,
                      max_texture_size=max_texture_size, flip_normal=index in normal_images,
                      override=texture_overrides.get(index) if texture_overrides else None)
        images.append(name)
    text='#usda 1.0\n(defaultPrim = "Aircraft"\nupAxis = "Y"\nmetersPerUnit = 1)\ndef Xform "Aircraft" (kind = "component") {\n'
    text+=' def Scope "Materials" {\n'+'\n'.join(material_usd(i,materials[i],source.doc,images) for i in used)+'\n }\n'
    for i,m in enumerate(meshes):
        material=materials[m['material']]
        double=material.get('doubleSided',False)
        text+=f' def Mesh "Part{i}" (prepend apiSchemas = ["MaterialBindingAPI"]) {{\n'
        text+='  uniform token subdivisionScheme = "none"\n  uniform token orientation = "rightHanded"\n'
        text+=f'  bool doubleSided = {str(double).lower()}\n  rel material:binding = </Aircraft/Materials/M{m["material"]}>\n'
        text+='  int[] faceVertexCounts = ['+', '.join(['3']*len(m['f']))+']\n'
        text+='  int[] faceVertexIndices = ['+', '.join(map(str,m['f'].ravel()))+']\n'
        text+='  point3f[] points = ['+vectors(m['p'])+']\n'
        text+='  normal3f[] normals = ['+vectors(m['n'])+'] (interpolation = "vertex")\n'
        if m['uv'] is not None:
            uv=m['uv'].copy();uv[:,1]=1-uv[:,1]
            text+='  texCoord2f[] primvars:st = ['+vectors(uv)+'] (interpolation = "vertex")\n'
        elif any(key.endswith('Texture') for key in material['pbrMetallicRoughness']):
            raise ValueError('Textured mesh has no UV0 coordinates')
        text+='  float3[] extent = ['+vectors([m['p'].min(0),m['p'].max(0)])+']\n }\n'
    text+='}\n';ascii=folder/'aircraft.usda';crate=folder/'aircraft.usdc';ascii.write_text(text)
    subprocess.run(['usdcat',str(ascii),'-o',str(crate)],check=True)
    subprocess.run(['usdzip',str(package),'--asset',str(crate)],check=True)
    subprocess.run(['usdchecker',str(package)],check=True)
    return images


def align_airframe(source, meshes, filename):
    points = np.concatenate([mesh["p"] for mesh in meshes])
    bounds = [points.min(0), points.max(0)]
    # Both sources point along +Z. Center vertically on the forward barrel.
    barrel = points[(abs(points[:, 0]) < 0.4) & (points[:, 2] > 1) & (points[:, 2] < 2.3)]
    pivot = (bounds[0] + bounds[1]) / 2
    pivot[1] = (barrel[:, 1].min() + barrel[:, 1].max()) / 2
    scale = 72.7 / np.ptp(points[:, 2])
    rotation = np.diag([-1., 1., -1.])
    for mesh in meshes:
        mesh["p"] = (mesh["p"] - pivot) @ rotation * scale
        mesh["n"] = mesh["n"] @ rotation

    final = np.concatenate([mesh["p"] for mesh in meshes])
    return dict(source=filename, sha256=hashlib.sha256(source.raw).hexdigest(),
                attribution=source.doc["asset"].get("extras"), runtime=AIRFRAME,
                sourceWorldBounds=[v.tolist() for v in bounds], sourceWorldPivot=pivot.tolist(),
                metersPerSourceUnit=float(scale),
                rotation="180 degrees around +Y after flattening scene transforms; nose -Z, up +Y",
                bounds=[final.min(0).tolist(), final.max(0).tolist()], lengthMeters=float(np.ptp(final[:, 2])),
                spanMeters=float(np.ptp(final[:, 0])), triangles=sum(len(mesh["f"]) for mesh in meshes),
                meshes=len(meshes), materials=len(source.doc["materials"]), omittedAlternateFanMeshes=source.omitted,
                uvSet="TEXCOORD_0 (all referenced textures use set 0)")


def write_lufthansa_paint(source, folder):
    folder.mkdir(parents=True)
    recipe = {}
    textures = {}
    for index, material in enumerate(source.doc["materials"]):
        pbr = material["pbrMetallicRoughness"]
        texture = source.doc["textures"][pbr["baseColorTexture"]["index"]]
        image = texture["source"]
        if image not in textures:
            extension = {"image/png": "png", "image/jpeg": "jpg"}[source.doc["images"][image]["mimeType"]]
            textures[image] = f"texture-{image}.{extension}"
            write_texture(source, image, folder / textures[image])
        paint = dict(baseColor=textures[image])
        # SceneKit reads the same packed metalness and roughness channels in
        # both originals. Retain that texture when replacing the color atlas.
        if "metallicRoughnessTexture" not in pbr:
            paint["roughness"] = pbr["roughnessFactor"]
        recipe[f"M{index}"] = paint
    (folder / "materials.json").write_text(json.dumps(recipe, indent=2) + "\n")
    return list(textures.values())


def convert(sources):
    records = [align_airframe(source, meshes, filename) for source, meshes, filename in sources]
    (white, base_meshes, _), (lufthansa, branded_meshes, _) = sources
    if len(base_meshes) != len(branded_meshes):
        raise ValueError("A380 liveries must have matching mesh parts")
    for base, branded in zip(base_meshes, branded_meshes):
        if (base["material"] != branded["material"]
                or any(not np.array_equal(base[key], branded[key]) for key in ("f", "uv"))
                or any(not np.allclose(base[key], branded[key], rtol=0, atol=1e-6) for key in ("p", "n"))):
            raise ValueError("A380 liveries must share positions, normals, faces, and UVs")

    with tempfile.TemporaryDirectory(prefix="aerotrack-a380-") as temporary:
        folder = pathlib.Path(temporary)
        package = folder / AIRFRAME
        records[0]["textures"] = write_package(white, base_meshes, package)
        records[1]["textures"] = write_lufthansa_paint(lufthansa, folder / LUFTHANSA_PAINT)
        records[1]["materialOverrides"] = {"lufthansa": str(LUFTHANSA_PAINT / "materials.json")}
        RUNTIME.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(package, RUNTIME / AIRFRAME)
        shutil.copytree(folder / LUFTHANSA_PAINT, RUNTIME / LUFTHANSA_PAINT, dirs_exist_ok=True)
    return records


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--inspect", action="store_true")
    args = parser.parse_args()
    sources = []
    for filename in ("A380.glb", "A380_lufthansa.glb"):
        source = GLB(SOURCE / filename)
        meshes = source.meshes()
        points = np.concatenate([mesh["p"] for mesh in meshes])
        triangles = sum(len(mesh["f"]) for mesh in meshes)
        print(filename, "bounds", points.min(0), points.max(0), "triangles", triangles,
              "meshes", len(meshes), "omitted", len(source.omitted))
        print("Tail/top source location", points[points[:, 1] > points[:, 1].max() - 0.1].mean(0))
        sources.append((source, meshes, filename))
    if not args.inspect:
        records = convert(sources)
        OUT.mkdir(parents=True, exist_ok=True)
        (OUT / "manifest.json").write_text(json.dumps(records, indent=2) + "\n")


if __name__ == "__main__":
    main()
