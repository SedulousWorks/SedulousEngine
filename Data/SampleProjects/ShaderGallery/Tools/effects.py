#!/usr/bin/env python3
"""effects.py: the distortion bay's own assets, written through the editor's MCP tools.

- HeatHaze_mask: the heat haze's offset map (textures.py writes it into generated/), imported into
  Textures; its name makes it linear data.

- ShockRing: a ring that grows across the floor and fades, one every second and a half: a flat
  billboard (it lies on the floor, not facing the camera) whose blend is Distortion and whose
  shape is a ring, so it draws no colour and pushes the floor's tiles out from its centre.

The project needs the particles plugin: the first run enables it and stops, for the project to be
opened again. The effect starts from the engine's own new effect (asset_create, then asset_data_read), so the
fields this does not set keep the engine's defaults. Initializers and behaviors are stored by their
type's full name, their fields in an object after it.
"""
import copy, os, sys
import xml.etree.ElementTree as ET
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from scenegen import mcp, num, assets


def fnv(text):
    h = 14695981039346656037
    for b in text.encode():
        h = ((h ^ b) * 1099511628211) & 0xFFFFFFFFFFFFFFFF
    return h


def el(kind, name, value=None):
    e = ET.Element(kind)
    if name is not None:
        e.set("name", name)
    if value is not None:
        e.text = num(value)
    return e


def vec(name, values, keys="xyzw"):
    o = el("object", name)
    for k, v in zip(keys, values):
        o.append(el("f32", k, float(v)))
    return o


def module(name, *fields):
    o = el("object", None)
    o.append(el("string", "type", "Particles." + name))
    body = el("object", None)
    for f in fields:
        body.append(f)
    o.append(body)
    return o


def position():
    """Every particle born at the effect's own position (EmissionShape Point)."""
    return module("PositionInitializer", el("u8", "type", 0), el("f32", "radius", 0.0), vec("extents", (0, 0, 0)),
                  el("f32", "angle", 0.7853982), el("f32", "arc", 1.0), el("bool", "emitFromShell", False),
                  el("bool", "localSpace", False))


def lifetime(seconds):
    return module("LifetimeInitializer", el("f32", "min", float(seconds)), el("f32", "max", float(seconds)))


CUBIC, LINEAR, FLAT = 2, 1, 3  # CurveKeyInterpolation.Cubic and Linear, CurveTangentMode.Flat


def curve(name, keys, interpolation=CUBIC):
    """A float curve, in an object of its own: the key count, then each key with flat tangents."""
    out = el("object", name)
    out.append(el("i32", "keyCount", len(keys)))
    for t, v in keys:
        k = el("object", "key")
        for n, x in (("time", t), ("value", v), ("tangentIn", 0.0), ("tangentOut", 0.0)):
            k.append(el("f32", n, float(x)))
        k.append(el("u8", "interpolation", interpolation))
        k.append(el("u8", "tangentMode", FLAT))
        out.append(k)
    return out


def size_over_life(*keys):
    """keys: (t, size) pairs, the particle's size on both axes, absolute; linear, so a ring grows
    at one speed."""
    return module("SizeOverLifetimeBehavior", curve("size", keys, LINEAR), el("bool", "separateAxes", False),
                  curve("sizeY", ()))


def alpha_over_life(*keys):
    """keys: (t, alpha) pairs, eased between them. A distortion's alpha scales its strength."""
    return module("AlphaOverLifetimeBehavior", curve("curve", keys))


DISTORTION = 4           # ParticleBlendMode.Distortion
HORIZONTAL = 2           # ParticleRenderMode.HorizontalBillboard
RING = 1                 # DistortionShape.Ring


def shock_ring(template):
    s = copy.deepcopy(template)
    fields = {}
    for child in s:
        fields.setdefault(child.get("name"), child)
    for name, value in (("maxParticles", 4), ("name", "Ring"), ("seed", fnv("gallery.fx::Ring")),
                        ("desiredMode", 0), ("simSpace", 0), ("blend", DISTORTION),
                        ("render", HORIZONTAL), ("soft", False),
                        ("distortionShape", RING), ("distortionStrength", 1.0),
                        ("distortionRadius", 0.8), ("distortionWidth", 0.12)):
        fields[name].text = num(value)
    fields["textureRef"].text = "00000000-0000-0000-0000-000000000000"
    emitter = fields["emitter"]
    for n, v in (("mode", 0), ("spawnRate", 1.0 / 1.5), ("burstCount", 0), ("burstInterval", 0.0),
                 ("burstCycles", 0), ("isEmitting", True), ("duration", 0.0), ("looping", True)):
        emitter.find("*[@name='%s']" % n).text = num(v)
    for key, items in (("initializers", [position(), lifetime(1.5)]),
                       ("behaviors", [size_over_life((0, 0.4), (1, 3.4)),
                                      alpha_over_life((0, 1), (0.6, 0.8), (1, 0))])):
        arr = fields[key]
        for old in list(arr):
            arr.remove(old)
        for item in items:
            arr.append(item)
        arr.set("count", str(len(items)))
    return s


def effect(name, build):
    found = [a["guid"] for a in assets() if a["name"] == name and a["type"] == "ParticleEffectAsset"]
    guid = found[0] if found else mcp("asset_create", {"creator": "Particle Effect", "name": name,
                                                       "group": "Effects"})["guid"]
    root = ET.fromstring(mcp("asset_data_read", {"guid": guid})["xml"])
    payload = root.find("object[@name='payload']").find("object")
    payload.find("string[@name='name']").text = name
    systems = payload.find("array[@name='systems']")
    template = copy.deepcopy(systems[0])  # the engine's defaults (a rewrite keeps them too)
    for old in list(systems):
        systems.remove(old)
    systems.append(build(template))
    systems.set("count", "1")
    # The system's sprite, by asset path: the ring has none.
    paths = payload.find("array[@name='texturePaths']")
    for old in list(paths):
        paths.remove(old)
    paths.append(el("string", None, ""))
    paths.set("count", "1")
    mcp("asset_data_write", {"guid": guid, "xml": ET.tostring(root, encoding="unicode")})
    print(name, guid)
    return guid


# The particles plugin, enabled once: a host loads a project's plugins when it opens it.
state = {e["id"]: e.get("state") for e in mcp("plugin_list", {}).get("plugins", [])}
if state.get("particles") != "loaded":
    if "particles" not in state:
        mcp("plugin_enable", {"id": "particles", "path": "", "platforms": []})
    raise SystemExit("the particles plugin is enabled: reopen the project, then run effects.py again")

if not any(a["name"] == "HeatHaze_mask" and a["type"] == "TextureAsset" for a in assets()):
    mcp("asset_import", {"source": os.path.join(HERE, "generated", "HeatHaze_mask.png"), "group": "Textures"})
effect("ShockRing", shock_ring)
mcp("asset_cook", {})
