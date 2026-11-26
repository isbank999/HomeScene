import unittest
from unittest.mock import patch
from contract import Failure
from bounded_fit import envelope


class FitTests(unittest.TestCase):
    def setUp(self):
        self.source={'layout':{'rooms':[{'height':2.8,'sourceObjects':[{'id':'bed'}]}]}}
        self.item={'sourceObjectID':'bed','dimensions':[2,.5,2],
                   'transform':[1,0,0,0,0,1,0,0,0,0,1,0,0,.25,0,1],
                   'fitPolicy':{'heightMode':'asset-proportions','assetExtentsZUp':[2,2,1.1]}}
        p=patch('bounded_fit.floor_y',return_value=0);p.start();self.addCleanup(p.stop)

    def test_headboard_height_does_not_shrink_bed_footprint(self):
        self.assertEqual(envelope(self.source,self.item),[2,2,1.1])
        self.assertEqual(self.item['dimensions'],[2,.5,2])

    def test_ceiling_caps_tall_details(self):
        self.item['fitPolicy']['assetExtentsZUp'][2]=10
        self.assertAlmostEqual(envelope(self.source,self.item)[2],2.65)

    def test_scan_height_policy_is_unchanged(self):
        self.item['fitPolicy']={}
        self.assertEqual(envelope(self.source,self.item),[2,2,.5])

    def test_bad_proportions_are_rejected(self):
        self.item['fitPolicy']['assetExtentsZUp'][0]=0
        with self.assertRaises(Failure):envelope(self.source,self.item)

    def test_registered_connected_part_preserves_support_offset(self):
        self.item['fitPolicy']={'heightMode':'source-placement','preserveSourcePlacement':True,
                               'assetBoundsZUp':[[-.4,-.4,.17],[.4,.4,.65]]}
        self.assertEqual(envelope(self.source,self.item),[2,2,.65])
        self.assertEqual(self.item['dimensions'],[2,.5,2])
        for bounds in ([[-2,-.4,.1],[.4,.4,.65]],[[-.4,-.4,-.1],[.4,.4,.65]],[[-.4,-.4,.17],[.4,.4,4]]):
            self.item['fitPolicy']['assetBoundsZUp']=bounds
            with self.assertRaises(Failure):envelope(self.source,self.item)
