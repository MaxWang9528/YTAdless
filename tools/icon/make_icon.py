# /// script
# requires-python = "==3.13.*"
# dependencies = ["bpy>=5", "shapely>=2", "resvg-py", "pillow"]
# [[tool.uv.index]]
# url = "https://download.blender.org/pypi/"
# ///
"""Renders the app icon -> Config/AppIcon.png with Blender's Cycles (installed by uv, ~400 MB).

  uv run tools/icon/make_icon.py [out.png] [--size 1024] [--samples 160]

The blank iOS icon grid with a 3D glass YouTube logo shattering above it.
1 Blender unit = 100 px of the 1024 px icon; x right, y up, z towards the viewer.
"""
import argparse, math, random, tempfile
from pathlib import Path

import bpy, resvg_py
from mathutils import Euler, Matrix, Vector
from PIL import Image
from shapely import affinity
from shapely.geometry import Polygon

SEED = 4
LOGO_W = 7.9                             # logo width
THICK, BEVEL = .85, .11                  # glass thickness and edge bevel
IMPACT = (1.75, 1.0)                     # where the glass was hit, from the logo's centre
RAYS, RINGS = 11, (0, .75, 1.75, 3.5, 20)  # crack pattern around IMPACT
SPREAD, LIFT, TILT = .75, 1.5, 38        # near IMPACT: drift outwards, drift up, tumble (degrees)
SPLINTERS = 22
POSE = (-16, 17, -3)                     # tilt of the whole logo, degrees
HEIGHT = 1.7                             # logo centre above the grid
RED, WHITE = (1, .012, .035), (1, 1, 1)

ap = argparse.ArgumentParser()
ap.add_argument("out", nargs="?", default=str(Path(__file__).parents[2] / "Config/AppIcon.png"))
ap.add_argument("--size", type=int, default=1024)
ap.add_argument("--samples", type=int, default=160)
args = ap.parse_args()
rnd = random.Random(SEED)


# --- 2D shapes -------------------------------------------------------------------------------
def bez(p0, p1, p2, p3, n=16):
    for i in range(1, n + 1):
        t, u = i / n, 1 - i / n
        yield tuple(u**3*a + 3*u*u*t*b + 3*u*t*t*c + t**3*d for a, b, c, d in zip(p0, p1, p2, p3))


def logo():
    """YouTube icon in its 24-unit box (one quadrant, mirrored), centred on the origin."""
    q = [(12, 3.545)]
    q += bez(q[-1], (12, 3.545), (19.505, 3.545), (21.376, 4.05))
    q += bez(q[-1], (22.41, 4.33), (23.22, 5.15), (23.498, 6.186))
    q += bez(q[-1], (24, 8.07), (24, 12), (24, 12))
    right = q + [(x, 24 - y) for x, y in reversed(q)]
    body = Polygon(right + [(24 - x, y) for x, y in reversed(right)]).buffer(0)
    play = Polygon([(9.545, 15.568), (9.545, 8.432), (15.818, 12)])
    k = LOGO_W / 24
    place = lambda g: affinity.affine_transform(g, [k, 0, 0, -k, -12*k, 12*k])
    return place(body), place(play)


def cells():
    """Radial cracks crossed by jittered rings, like struck glass."""
    ang = [2*math.pi*(i + rnd.uniform(-.28, .28))/RAYS for i in range(RAYS)]
    pts = []
    for a in ang:
        row = []
        for r in RINGS:
            jit = 0 < r < 10
            rr, aa = r*(rnd.uniform(.8, 1.22) if jit else 1), a + (rnd.uniform(-.08, .08) if jit else 0)
            row.append((IMPACT[0] + rr*math.cos(aa), IMPACT[1] + rr*math.sin(aa)))
        pts.append(row)
    for i in range(RAYS):
        a, b = pts[i], pts[(i + 1) % RAYS]
        for j in range(len(RINGS) - 1):
            yield Polygon([a[j], a[j+1], b[j+1], b[j]]).buffer(0)


def grid_png(path):
    S = 2048
    lines = "".join(f'<path d="M{v*S} 0V{S}M0 {v*S}H{S}"/>' for v in (.13, .355, .5, .645, .87))
    lines += f'<path d="M0 0L{S} {S}M{S} 0L0 {S}"/>'
    lines += "".join(f'<circle cx="{S/2}" cy="{S/2}" r="{r*S}"/>' for r in (.145, .205, .37))
    svg = (f'<svg xmlns="http://www.w3.org/2000/svg" width="{S}" height="{S}">'
           '<linearGradient id="bg" x2="0" y2="1"><stop stop-color="#fff"/>'
           '<stop offset="1" stop-color="#e9ebee"/></linearGradient>'
           f'<rect width="{S}" height="{S}" fill="url(#bg)"/>'
           f'<g fill="none" stroke="#bfc3c9" stroke-width="8">{lines}</g></svg>')
    Path(path).write_bytes(bytes(resvg_py.svg_to_bytes(svg_string=svg)))


# --- Blender ---------------------------------------------------------------------------------
bpy.ops.wm.read_factory_settings(use_empty=True)
scene = bpy.context.scene
link = scene.collection.objects.link


def material(name):
    m = bpy.data.materials.new(name)
    nt = m.node_tree
    nt.nodes.clear()
    return m, nt, nt.nodes.new("ShaderNodeOutputMaterial")


def glass(name, color, shadow, rough, transmission):
    """Refractive glass whose shadow is plain tinted light (clean and quick, unlike caustics)."""
    m, nt, out = material(name)
    b = nt.nodes.new("ShaderNodeBsdfPrincipled")
    for k, v in {"Base Color": (*color, 1), "Roughness": rough, "IOR": 1.47,
                 "Transmission Weight": transmission, "Specular IOR Level": .5}.items():
        b.inputs[k].default_value = v
    t = nt.nodes.new("ShaderNodeBsdfTransparent")
    t.inputs["Color"].default_value = (*shadow, 1)
    lp, mix = nt.nodes.new("ShaderNodeLightPath"), nt.nodes.new("ShaderNodeMixShader")
    nt.links.new(lp.outputs["Is Shadow Ray"], mix.inputs[0])
    nt.links.new(b.outputs[0], mix.inputs[1])
    nt.links.new(t.outputs[0], mix.inputs[2])
    nt.links.new(mix.outputs[0], out.inputs["Surface"])
    return m


def slab(geom, mat, origin, bevel=BEVEL, thick=THICK):
    """Extrude a shapely (multi)polygon, bevelled inwards, with its origin at `origin`."""
    cu = bpy.data.curves.new("shard", "CURVE")
    cu.dimensions, cu.fill_mode = "2D", "BOTH"
    cu.extrude, cu.bevel_depth, cu.bevel_resolution, cu.offset = thick/2 - bevel, bevel, 3, -bevel
    for p in getattr(geom, "geoms", [geom]):
        if p.geom_type != "Polygon" or p.area < .004:
            continue
        for ring in (p.exterior, *p.interiors):
            c = list(ring.coords)[:-1]
            s = cu.splines.new("POLY")
            s.points.add(len(c) - 1)
            s.use_cyclic_u = True
            for q, (x, y) in zip(s.points, c):
                q.co = (x - origin[0], y - origin[1], 0, 1)
    if not cu.splines:
        return None
    tmp = bpy.data.objects.new("tmp", cu)
    link(tmp)
    me = bpy.data.meshes.new_from_object(tmp.evaluated_get(bpy.context.evaluated_depsgraph_get()))
    bpy.data.objects.remove(tmp)
    import bmesh
    bm = bmesh.new()
    bm.from_mesh(me)
    bmesh.ops.remove_doubles(bm, verts=bm.verts, dist=1e-4)
    bmesh.ops.recalc_face_normals(bm, faces=bm.faces)
    bm.to_mesh(me)
    bm.free()
    me.shade_smooth()
    me.set_sharp_from_angle(angle=math.radians(32))
    me.materials.clear()
    me.materials.append(mat)
    ob = bpy.data.objects.new("shard", me)
    link(ob)
    return ob


red = glass("red", RED, (.95, .17, .21), 0, 1)
white = glass("white", WHITE, (.8, .6, .62), .08, .45)
pose = Matrix.Translation((0, 0, HEIGHT)) @ Euler([math.radians(a) for a in POSE]).to_matrix().to_4x4()

body, play = logo()
for cell in cells():
    piece = cell.intersection(body).buffer(-.012, join_style="mitre")
    if piece.area < .03:
        continue
    c = piece.centroid
    v = Vector((c.x - IMPACT[0], c.y - IMPACT[1], 0))
    near = math.exp(-v.length/1.35)
    out = v.normalized()
    tilt = math.radians(TILT)*near
    spin = (Euler((rnd.uniform(-1, 1)*tilt, rnd.uniform(-1, 1)*tilt, rnd.uniform(-.7, .7)*tilt)).to_matrix()
            @ Euler([math.radians(rnd.uniform(-2.2, 2.2)) for _ in range(3)]).to_matrix())
    pos = Vector((c.x, c.y, 0)) + out*(SPREAD*near + .035*v.length) + Vector((0, 0, LIFT*near*rnd.uniform(.5, 1.2)))
    for part, mat in ((piece.difference(play.buffer(.01)), red), (piece.intersection(play), white)):
        ob = slab(part, mat, (c.x, c.y)) if not part.is_empty else None
        if ob:
            ob.matrix_world = pose @ Matrix.Translation(pos) @ spin.to_4x4()

for _ in range(SPLINTERS):  # small bits thrown out of the hole
    a, r, s = rnd.uniform(-.6, 2.9), rnd.uniform(.3, 3.0), rnd.uniform(.1, .27)
    tri = Polygon([(s*f*math.cos(t), s*f*math.sin(t)) for t, f in ((0, 1.4), (2.1, .8), (4.0, 1))])
    ob = slab(tri, red, (0, 0), bevel=.02, thick=s*.7)
    p = Vector((IMPACT[0] + r*math.cos(a), IMPACT[1] + r*math.sin(a), rnd.uniform(.9, 2.6)))
    ob.matrix_world = pose @ Matrix.Translation(p) @ Euler([rnd.uniform(0, 6.28) for _ in range(3)]).to_matrix().to_4x4()

# Grid: an unlit picture, darkened only where the lit copy of it is in shadow.
tmpdir = tempfile.mkdtemp()
grid_png(f"{tmpdir}/grid.png")
me = bpy.data.meshes.new("grid")
h = 5.12
me.from_pydata([(-3*h, -3*h, 0), (3*h, -3*h, 0), (3*h, 3*h, 0), (-3*h, 3*h, 0)], [], [(0, 1, 2, 3)])
uv = me.uv_layers.new()
for l, co in zip(uv.data, ((-1, -1), (2, -1), (2, 2), (-1, 2))):
    l.uv = co
m, nt, out = material("grid")
tex = nt.nodes.new("ShaderNodeTexImage")
tex.image, tex.extension = bpy.data.images.load(f"{tmpdir}/grid.png"), "EXTEND"
bsdf = nt.nodes.new("ShaderNodeBsdfDiffuse")
nt.links.new(tex.outputs[0], bsdf.inputs[0])
nt.links.new(bsdf.outputs[0], out.inputs["Surface"])
me.materials.append(m)
link(bpy.data.objects.new("grid", me))


def area(loc, size, power, target=(0, 0, 1), color=(1, 1, 1)):
    l = bpy.data.lights.new("area", "AREA")
    l.shape, l.size, l.size_y, l.energy, l.color = "RECTANGLE", *size, power, color
    o = bpy.data.objects.new("area", l)
    o.location = loc
    o.rotation_euler = (Vector(target) - Vector(loc)).to_track_quat("-Z", "Y").to_euler()
    link(o)


area((-7, 9, 13), (5, 5), 1600)          # key: soft shadow to the lower right
area((9, 3, 7), (1.2, 9), 330)           # strip: highlight along the right-hand edges
area((-10, -5, 6), (1.2, 8), 220)        # strip: lower left edges
world = bpy.data.worlds.new("w")
scene.world = world
world.node_tree.nodes["Background"].inputs[0].default_value = (1, 1, 1, 1)
world.node_tree.nodes["Background"].inputs[1].default_value = .5
# Mirror-like reflections see a dimmer room, so the glass keeps its colour and the lights stand out.
wl = world.node_tree
lp, dim = wl.nodes.new("ShaderNodeLightPath"), wl.nodes.new("ShaderNodeMapRange")
dim.inputs["To Min"].default_value, dim.inputs["To Max"].default_value = .5, .12
wl.links.new(lp.outputs["Is Glossy Ray"], dim.inputs["Value"])
wl.links.new(dim.outputs[0], wl.nodes["Background"].inputs[1])

cam = bpy.data.cameras.new("cam")
D = 30
cam.sensor_width, cam.lens = 36, 36*D/(2*h)
co = bpy.data.objects.new("cam", cam)
co.location = (0, 0, D)
link(co)
scene.camera = co

r = scene.render
r.engine = "CYCLES"
r.resolution_x = r.resolution_y = args.size
r.image_settings.file_format = "PNG"
r.filepath = f"{tmpdir}/out.png"
scene.view_settings.view_transform = "Standard"
cy = scene.cycles
cy.samples, cy.use_denoising, cy.seed = args.samples, True, 1
cy.max_bounces, cy.transmission_bounces, cy.transparent_max_bounces = 24, 20, 24
cy.caustics_reflective = cy.caustics_refractive = False
cy.sample_clamp_indirect = 6
bpy.ops.render.render(write_still=True)
Image.open(r.filepath).convert("RGB").save(args.out, optimize=True)  # iOS icons must be opaque
print(args.out)
