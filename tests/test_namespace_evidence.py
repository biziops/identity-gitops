from operations.occupancy.namespace_evidence import memberships, read_cost


def test_agreement_required():
    status=dict(observedGeneration=3,conditions=[dict(type='Ready',status='True')],managedNamespaces=['app'])
    tenant=dict(metadata=dict(name='a',generation=3),spec=dict(lifecycle='Active'),status=status)
    labels={'saas.re8ch.com/tenant':'a','tenancy.re8ch.com/tenant':'a',
            'tenancy.re8ch.com/managed':'true','tenancy.re8ch.com/managed-by':'tenant-control-controller'}
    ns=dict(metadata=dict(name='app',uid='00000000-0000-4000-8000-000000000001',labels=labels),
            status={'phase':'Active'})
    def rows():
        return list(memberships([tenant],[ns],['a']))
    assert rows()[0]['tenant_ref']=='a'
    other = dict(tenant, metadata=dict(name='b', generation=3))
    assert not list(memberships([tenant,other,tenant],[ns],['a','b']))
    assert list(memberships([tenant,tenant],[ns],['a']))==rows()
    status['observedGeneration']=2
    assert not rows()
    status['observedGeneration']=3
    labels['saas.re8ch.com/tenant']='b'
    assert not rows()


def test_no_implicit_allocation():
    item=dict(properties={'namespace':'app'},start='a',end='b',cpuCoreHours=2)
    r=read_cost(dict(code=200,data=[{'__idle__':item,'app':item,'other':item}]))
    assert list(r)==['app'] and r['app']['cpuCoreHours']=='2' and 'ramByteHours' not in r['app']


def test_completed_minute_only():
    from operations.occupancy.namespace_evidence import allocation_path
    assert allocation_path(7259.99).endswith('?window=3600,7200&aggregate=namespace&resolution=1m')
    item=dict(properties={'namespace':'app'},start='a',end='b',minutes=0,cpuCoreHours=0)
    assert read_cost(dict(code=200,data=[{'app':item}])) == {}
