"""fm3_bias.py: how sharp the game samples each track texture (2026-12-14): the mip bias in its fetch constants, by shader and sampler.

tools/fm3_bias.json {shader: {sampler register: bias}} was read from the running game (REGPU_LOG_PS over every track shader, ten tracks;
work/biasall.ps1, biastab.py). The rule behind it: plain textures -1.1875, lightmaps -0.75, road lines and decals -1.59375, trees, bushes and
grass -0.375, the asphalt -1.375, normal maps, cubes and palettes 0. of() gives the biases of a recipe's textures in its own order.
"""
import json
import os

T = json.load(open(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'fm3_bias.json')))


def default(shader):
    if shader.startswith(('tree', 'bush', 'grass')):
        return -0.375
    if shader.startswith(('rdline', 'rddet')):
        return -1.59375
    return -1.1875


def one(shader, reg=0):
    shader = shader.lower()
    return T.get(shader, {}).get(str(reg), default(shader))


def of(shader, slots, recipe_slots):
    """slots: the material's texture by sampler register; recipe_slots: the recipe's textures (the same numbers) in its order."""
    return [one(shader, slots.index(s) if s in slots else 0) for s in recipe_slots]
