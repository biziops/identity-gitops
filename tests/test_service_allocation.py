from operations.occupancy.service_cost import allocate, D
import unittest


class Allocation(unittest.TestCase):
    def test_contract(self):
        node=dict(name='n',status='confirmed',currency='CNY',annualCost=8760,
                  annualConnectivityCost=4380,allocationWeights=dict(cpu=1,ram=0))
        def sample(ns,n='n'):
            return (dict(namespace=ns,node=n),1)
        metrics=dict(cpuCapacity=[(dict(node='n'),4)],cpu=[sample('a'),sample('b')],
                     memory=[sample('a','other')],network=[sample('a')],
                     pvc=[(dict(exported_namespace='a'),1)],stored=[])
        mapping=dict(namespaces=dict(a='app',b='_storage'),bucket='object')
        r=allocate([node],metrics,mapping)
        app=r['services']['app']
        self.assertEqual(app['gaps'],['unpriced-node'])
        self.assertEqual(D(app['amounts']['5130']),3)
        self.assertEqual(D(app['amounts']['5160']),12)
        self.assertEqual(sum(D(x) for s in r['services'].values() for x in s['amounts'].values()),24)
        with self.assertRaises(ValueError):
            allocate([node,node],metrics,mapping)
