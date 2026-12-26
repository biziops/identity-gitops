from decimal import Decimal
import pytest
from operations.occupancy.price_nodes import rates


def case():
    nodes = [dict(name=str(i), currency='CNY', status='confirmed', annualCost=8760,
                  allocationWeights=dict(cpu=.5,ram=.5)) for i in range(5)]
    nodes[3].update(status='pending',annualCost=None)
    nodes[4].update(annualCost=0,costAllocation='included-in-provider')
    catalog=dict(kind='NodeCostCatalog',metadata=dict(effectiveFrom='2020-01-01T00:00:00Z',currency='CNY'),nodes=nodes)
    caps=[dict(metric=dict(node=str(i)),value=[0,'2']) for i in range(5)]
    usage=[dict(metric=dict(node=str(i),tenant=t),value=[0,'2']) for i in range(5) for t in ('a','b')]
    return catalog,[1800000000,'tenant',dict(cpu=(caps,usage),ram=(caps,usage))]


def test_disjoint_pools_and_estimates():
    rows = rates(*case())['rows']
    assert sum(r.get('pool',0) for r in rows)==3
    assert rows[0]['attributed']==dict(a=Decimal('.25'),b=Decimal('.25'))
    assert rows[3]['estimate_rate']==Decimal('.25') and 'pool' not in rows[3]
    assert rows[4]['status']=='included' and 'estimate_rate' not in rows[4]


def test_reject_duplicate_series_or_invalid_price():
    catalog, probe=case()
    catalog['nodes'][0]['annualCost']='NaN'
    with pytest.raises(ValueError):
        rates(catalog,probe)
    catalog, probe=case()
    usage=probe[2]['cpu'][1]
    usage.append(usage[0])
    with pytest.raises(ValueError):
        rates(catalog,probe)
