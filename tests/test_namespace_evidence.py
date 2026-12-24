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


def personal_case():
    org='personal-00000000-0000-4000-8000-00000000000a'
    ok=dict(observedGeneration=1,conditions=[dict(type='Ready',status='True')])
    runtime=dict(metadata=dict(name='personal-standard',generation=1,uid='runtime'),spec=dict(lifecycle='Active'),
                 status=dict(ok,managedNamespaces=['personal-standard-default']))
    uid='00000000-0000-4000-8000-000000000002'
    claim=dict(metadata=dict(name='c',generation=1),
               spec=dict(tenantRef=org,namespaceName=org+'-default',operation='EnsurePresent'),
               status=dict(ok,namespaceUID=uid))
    ns=dict(metadata=dict(name=org+'-default',uid=uid,annotations={'tenancy.re8ch.com/tenant-uid':'runtime'},
                          labels={'saas.re8ch.com/tenant':org,'tenancy.re8ch.com/tenant':org,
                                  'tenancy.re8ch.com/managed':'true',
                                  'tenancy.re8ch.com/managed-by':'tenant-control-controller'}),
            status={'phase':'Active'})
    return org,runtime,claim,ns


def test_personal_namespace_on_shared_runtime():
    org,runtime,claim,ns=personal_case()
    rows=list(memberships([runtime],[ns],[org],[claim]))
    assert rows==[dict(namespace=org+'-default',tenant_ref=org,uid=ns['metadata']['uid'])]
    # Without the record of the controller nothing is inferred from the name or the labels.
    assert not list(memberships([runtime],[ns],[org]))


def test_personal_namespace_needs_every_agreement():
    def refused(change, active=None):
        org,runtime,claim,ns=personal_case()
        change(runtime,claim,ns)
        return not list(memberships([runtime],[ns],[org] if active is None else active,[claim]))
    assert not refused(lambda r,c,n: None)
    assert refused(lambda r,c,n: None, active=[])
    assert refused(lambda r,c,n: r['status'].update(observedGeneration=0))
    assert refused(lambda r,c,n: r['metadata'].update(uid='other'))
    assert refused(lambda r,c,n: c['status'].update(observedGeneration=0))
    assert refused(lambda r,c,n: c['status'].update(namespaceUID='00000000-0000-4000-8000-000000000003'))
    assert refused(lambda r,c,n: c['spec'].update(operation='EnsureAbsent'))
    assert refused(lambda r,c,n: c['metadata'].update(deletionTimestamp='now'))
    assert refused(lambda r,c,n: n['metadata']['labels'].update({'tenancy.re8ch.com/tenant':'other'}))
    assert refused(lambda r,c,n: n['metadata']['annotations'].clear())


def test_personal_record_cannot_claim_other_namespaces():
    org,runtime,claim,ns=personal_case()
    other=dict(claim,spec=dict(claim['spec'],tenantRef='personal-00000000-0000-4000-8000-00000000000b'))
    active=[org,other['spec']['tenantRef']]
    assert not list(memberships([runtime],[ns],active,[claim,other]))
    # An organization with its own Tenant keeps that authority.
    own=dict(runtime,metadata=dict(name=org,generation=1,uid='own'),status=dict(runtime['status'],managedNamespaces=[]))
    assert not list(memberships([runtime,own],[ns],[org],[claim]))
    # Only personal organizations are read this way.
    claim['spec']['tenantRef']='app'
    ns['metadata']['labels'].update({'saas.re8ch.com/tenant':'app','tenancy.re8ch.com/tenant':'app'})
    assert not list(memberships([runtime],[ns],['app'],[claim]))


def test_no_implicit_allocation():
    item=dict(properties={'namespace':'app'},start='a',end='b',cpuCoreHours=2)
    r=read_cost(dict(code=200,data=[{'__idle__':item,'app':item,'other':item}]))
    assert list(r)==['app'] and r['app']['cpuCoreHours']=='2' and 'ramByteHours' not in r['app']


def test_completed_minute_only():
    from operations.occupancy.namespace_evidence import allocation_path
    assert allocation_path(7259.99).endswith('?window=3600,7200&aggregate=namespace&resolution=1m')
    item=dict(properties={'namespace':'app'},start='a',end='b',minutes=0,cpuCoreHours=0)
    assert read_cost(dict(code=200,data=[{'app':item}])) == {}
