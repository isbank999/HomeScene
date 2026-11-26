import copy,math,unittest
from PIL import Image
from contract import Failure
from furniture_surface_support import measure,support
from photo_surfaces import ray,displayed

I=[1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1]
def fixture(horizontal=False,rotation=0):
    transform=I.copy();normal=[0,0,1];offset=-2
    if horizontal:
        c=math.sqrt(.5);transform=[1,0,0,0,0,c,-c,0,0,c,c,0,0,1,0,1];normal=[0,1,0];offset=0
    photo={'id':'p','digest':'a'*64,'width':400,'height':400,
        'pose':{'transform':transform,'intrinsics':[300,0,0,0,300,0,200,200,1],'displayRotation':rotation}}
    obj={'id':'object','transform':I.copy(),'dimensions':[4,4,4]};obj['transform'][14]=-2
    item={'sourceObjectID':'object','photoID':'p','photoDigest':'a'*64,'cropDigest':'b'*64,
        'uprightCropRect':[0,0,400,400],'uprightImageSize':[400,400],'cropImageSize':[100,100]}
    values=[]
    for y in range(48):
        for x in range(48):
            origin,direction=ray(photo,displayed(((x+.5)/48,(y+.5)/48),rotation))
            denominator=sum(a*b for a,b in zip(normal,direction))
            distance=(offset-sum(a*b for a,b in zip(normal,origin)))/denominator if abs(denominator)>1e-8 else 0
            axial=-sum(direction[i]*transform[8+i] for i in range(3));z=distance*axial
            values.append(z if .18<=z<=6 else 0)
    return photo,obj,item,(48,48,values)

def measured(horizontal=False,rotation=0):
    p,o,i,d=fixture(horizontal,rotation)
    return i,measure(p,o,i,d,{'kind':'validated-app-depth','depthDigest':'c'*64})

class FurnitureSurfaceSupportTests(unittest.TestCase):
    def test_horizontal_bedding_cannot_be_headboard_evidence(self):
        item,surface=measured(True);mask=Image.new('L',(100,100),255)
        r=support('headboard',[0,0,100,100],item,surface,mask)
        self.assertEqual(r['status'],'orientation-contradiction');self.assertEqual(r['colourPixelSubset'],[])
        r=support('tabletop',[0,0,100,100],item,surface,mask)
        self.assertEqual(r['status'],'orientation-supported-proposal');self.assertFalse(r['partIdentityVerified'])

    def test_vertical_front_cannot_be_seat_and_camera_rotation_does_not_change_up(self):
        for rotation in (0,90,180,270):
            item,surface=measured(False,rotation);mask=Image.new('L',(100,100),255)
            self.assertEqual(support('seat',[0,0,100,100],item,surface,mask)['status'],'orientation-contradiction')
            self.assertEqual(support('cabinet_front',[0,0,100,100],item,surface,mask)['status'],'orientation-supported-proposal')

    def test_foreign_source_and_sampling_outside_measured_mask_are_refused(self):
        item,surface=measured();mask=Image.new('L',(100,100),0)
        self.assertEqual(support('headboard',[0,0,100,100],item,surface,mask)['status'],'insufficient-surface-samples')
        for key in ('cropDigest','photoDigest','sourceObjectID'):
            changed=copy.deepcopy(item);changed[key]='other'
            with self.assertRaises(Failure):support('headboard',[0,0,100,100],changed,surface,mask)

    def test_missing_depth_and_unsupported_roles_never_create_part_colours(self):
        item,surface=measured();mask=Image.new('L',(100,100),255)
        self.assertEqual(support('seat',[0,0,100,100],item,None,mask)['status'],'surface-evidence-unavailable')
        self.assertEqual(support('pillow',[0,0,100,100],item,surface,mask)['status'],'unsupported-part-surface-policy')
        p,o,i,d=fixture();empty=(48,48,[0]*2304)
        no=measure(p,o,i,empty,{'kind':'validated-app-depth','depthDigest':'c'*64})
        self.assertEqual(no['samples'],[])

    def test_depth_edges_and_pose_or_source_changes_cannot_invent_normals(self):
        p,o,i,d=fixture();before=copy.deepcopy((p,o,i,d));values=d[2].copy()
        for y in range(48):
            for x in range(48):values[y*48+x]=1 if x%4<2 else 3
        result=measure(p,o,i,(48,48,values),{'kind':'validated-app-depth','depthDigest':'c'*64})
        self.assertEqual(result['counts']['horizontal']+result['counts']['vertical']+result['counts']['slanted'],0)
        self.assertEqual((p,o,i,d),before)
        for mode in ('pose','source','depth'):
            pp,oo,ii,dd=copy.deepcopy((p,o,i,d))
            if mode=='pose':pp['pose']['transform'][0]=2
            if mode=='source':ii['photoDigest']='wrong'
            if mode=='depth':dd[2][0]=float('nan')
            with self.assertRaises(Failure):measure(pp,oo,ii,dd,{'kind':'validated-app-depth','depthDigest':'c'*64})

if __name__=='__main__':unittest.main()
