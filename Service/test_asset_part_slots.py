import copy,unittest
from contract import Failure,sha
from asset_part_slots import normalize,pack,unpack,geometry_fingerprint


def fixture():
    document={'asset':{'version':'2.0'},'materials':[{'name':'shared','pbrMetallicRoughness':{'baseColorFactor':[.5,.3,.2,1]}}],
        'meshes':[{'name':'same-geometry','primitives':[{'attributes':{'POSITION':0},'indices':1,'material':0}]}],
        'nodes':[{'name':'Seat','mesh':0},{'name':'Back','mesh':0,'translation':[0,1,0]}],
        'accessors':[{'count':3,'componentType':5126,'type':'VEC3'},{'count':3,'componentType':5123,'type':'SCALAR'}],
        'scenes':[{'nodes':[0,1]}],'scene':0}
    data=pack(document,[(0x004e4942,b'\0'*12)])
    return {'sha256':sha(data),'revision':'v1','approvalScope':'general-library','categories':['chair'],
        'provenance':'project-authored-fixture','finishSlots':{},'fitPolicy':{'scale':'uniform'}},data


class AssetPartSlotTests(unittest.TestCase):
    def test_shared_material_split_preserves_effective_geometry_and_defaults(self):
        asset,data=fixture();before=copy.deepcopy(asset);entry,new,receipt=normalize(asset,data)
        old,old_chunks=unpack(data);doc,chunks=unpack(new)
        self.assertEqual(chunks,old_chunks)
        self.assertEqual(geometry_fingerprint(old,old_chunks),geometry_fingerprint(doc,chunks))
        self.assertNotEqual(doc['nodes'][0]['mesh'],doc['nodes'][1]['mesh'])
        roles={node['name']:doc['meshes'][node['mesh']]['primitives'][0]['material'] for node in doc['nodes']}
        self.assertNotEqual(roles['Seat'],roles['Back'])
        for role in ('seat','backrest'):
            name=entry['finishBindings'][role][0];mat=next(m for m in doc['materials'] if m['name']==name)
            self.assertEqual(mat['pbrMetallicRoughness'],old['materials'][0]['pbrMetallicRoughness'])
        self.assertFalse(entry['automaticUseApproved']);self.assertEqual(asset,before)

    def test_unknown_part_external_or_scoped_asset_and_corrupt_bytes_refused(self):
        for mode in ('part','external','scope','bytes'):
            asset,data=fixture()
            if mode=='part':
                doc,chunks=unpack(data);doc['nodes'][0]['name']='UnregisteredPart';data=pack(doc,chunks);asset['sha256']=sha(data)
            if mode=='external':asset['provenance']='external-pilot'
            if mode=='scope':asset['sourceScope']={'room':'sample'}
            if mode=='bytes':data+=b'changed'
            with self.assertRaises(Failure):normalize(asset,data)


if __name__=='__main__':unittest.main()
