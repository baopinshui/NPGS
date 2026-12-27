"""Preserve shared transport kernels before production SPIR-V optimization."""
from pathlib import Path
import array
import struct
import sys

selected={'PlanetIncidentFieldMoments','PlanetIntegrateOpacitySource','PlanetIntegrateAtmosphere',
    'PlanetCloudSegmentTransmission','PlanetOceanDirect','PlanetIntersectGround',
    'PlanetReadCloudIncident','PlanetCloudInterval','PlanetEvaluateLocalMaterial'}
selected.update({'PlanetCloudEmission','PlanetViewGasInterval','PlanetPathLineSegment','PlanetPathTail',
    'PlanetPathUnoccludedSegment','PlanetPathSegment','PlanetPathDirectionalSource',
    'PlanetFiniteColumn','PlanetScaledColumn'})
selected.update({'PlanetReadCloudAmbient','PlanetCloudEmissionAmbient'})
selected.add('PlanetCloudLocalShadow')

def apply(path):
    words=array.array('I')
    words.frombytes(path.read_bytes())
    assert sys.byteorder=='little' and words[0]==0x07230203
    names={};i=5
    while i<len(words):
        count=words[i]>>16;op=words[i]&65535
        if op==5:
            names[words[i+1]]=words[i+2:i+count].tobytes().split(b'\0',1)[0].decode('utf-8').split('(',1)[0]
        if op==54 and names.get(words[i+2]) in selected:
            words[i+3]=(words[i+3]&~1)|2
        i+=count
    path.write_bytes(words.tobytes())
