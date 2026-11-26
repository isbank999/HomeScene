"""Apply source-bound wall face colours without altering source rectangles."""
from floor_photometry import validate_wall_evidence


def apply(source,g,walls,cells):
    evidence=validate_wall_evidence(source)
    for wall,cell in zip(walls,cells):
        for record in evidence:
            if record['roomID']!=cell['roomID'] or record['wallID']!=cell['wallID'] or record['along']!=cell['along']:continue
            material=g.material('observed_wall_'+str(len(g.scene.objects))+'_'+str(len(wall.data.materials)),record['color'],.75)
            index=len(wall.data.materials);wall.data.materials.append(material)
            for face in wall.data.polygons:
                if face.normal.y*record['side']<-.9:face.material_index=index
    return evidence
