import importlib.util
import json
from pathlib import Path
import copy
import pytest

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('cost_basis', ROOT/'tools/gnucash/cost_basis.py')
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)


def policy():
    return json.loads((ROOT/'tools/gnucash/example-cost-policy.json').read_text())


def choose(p, resource='cpu', at='2026-01-15T12:00:00Z'):
    return m.resolve(p, resource=resource, device='demo-node', region='demo-region', usage_class='on-demand', at=at)


def test_customer_overrides_reference_and_partial_fallback():
    p=policy()
    assert choose(p)['source']=='customer'
    assert choose(p,'ram')['source']=='fair-reference'
    assert m.estimate(p, quantity='3.5', quantity_unit='core-hour', resource='cpu', device='demo-node', region='demo-region', usage_class='on-demand', at='2026-01-15T12:00:00Z')['amountNumerator']=='7'


def test_placeholder_zero_is_not_free_but_explicit_customer_free_is():
    p=policy();p['rates'][0]['price']='0'
    assert choose(p)['source']=='fair-reference'
    p['rates'][0]['explicitFree']=True
    assert choose(p)['price']=='0'


def test_no_stale_or_mismatched_rate_and_no_gpu_guess():
    for resource, at in [('gpu','2026-01-15T12:00:00Z'),('cpu','2027-01-15T12:00:00Z')]:
        with pytest.raises(ValueError,match='unavailable'):choose(policy(),resource,at)
    p=policy();p['rates'][0]['status']='placeholder';p['rates'][1]['deviceClass']='different'
    with pytest.raises(ValueError,match='unavailable'):choose(p)


def test_ambiguous_rate_rejected_and_input_exact():
    p=policy();p['rates'].append(copy.deepcopy(p['rates'][0]))
    with pytest.raises(ValueError,match='ambiguous'):choose(p)
    for x in [0.1,'NaN','Infinity','-1']:
        with pytest.raises(ValueError):m.exact(x)


def test_no_estimate_can_authorize_accounting_or_change_selling_price():
    p=policy();r=choose(p)
    assert not r['accountingPosted'] and not r['serviceChargeAuthorized'] and r['estimated']
    before=r['policySha256'];p['rates'][0]['price']='0.05'
    assert choose(p)['policySha256']!=before


def test_closed_policy_schema():
    from jsonschema import Draft202012Validator
    schema=json.loads((ROOT/'contracts/billing-cost-policy.schema.json').read_text())
    validator=Draft202012Validator(schema);validator.validate(policy())
    p=policy();p['rates'][0]['cashConversionRate']='1'
    assert list(validator.iter_errors(p))


def test_quantity_dimension_mismatch_is_rejected():
    with pytest.raises(ValueError,match='unit mismatch'):
        m.estimate(policy(),quantity='10',quantity_unit='GiB-hour',resource='cpu',device='demo-node',region='demo-region',usage_class='on-demand',at='2026-01-15T12:00:00Z')


def analysis_module():
    import sys
    sys.modules['cost_basis']=m
    spec=importlib.util.spec_from_file_location('opencost_analysis',ROOT/'tools/gnucash/opencost_analysis.py')
    module=importlib.util.module_from_spec(spec);spec.loader.exec_module(module);return module


def allocation(**overrides):
    return {'code':200,'data':[{'demo':{'properties':{'node':'demo-node'},'start':'2026-01-15T12:00:00Z','end':'2026-01-15T13:00:00Z','cpuCoreHours':'3.5','ramByteHours':'17179869184','gpuHours':'0',**overrides}}]}


def test_opencost_allocations_use_exact_units_and_preserve_price_source():
    rows=analysis_module().analyze(allocation(),policy(),'demo-region')['rows']
    assert rows[0]['amountNumerator']=='7' and rows[0]['amountDenominator']=='50'
    assert rows[1]['quantityNumerator']=='16' and rows[1]['rate']['source']=='fair-reference'
    assert rows[2]['state']=='no-allocation'


def test_unmapped_and_stale_allocations_never_guess_free():
    module=analysis_module()
    assert module.analyze(allocation(properties={}),policy(),'demo-region')['rows'][0]['state']=='unavailable'
    result=module.analyze(allocation(start='2027-01-15T12:00:00Z',end='2027-01-15T13:00:00Z'),policy(),'demo-region')
    assert result['rows'][0]['state']=='unavailable' and not result['missingPriceIsZero']
    with pytest.raises(ValueError,match='decimal strings'):module.analyze(allocation(cpuCoreHours=0.1),policy(),'demo-region')


def test_price_window_change_requires_partition_before_valuation():
    result=analysis_module().analyze(allocation(start='2025-12-31T23:00:00Z',end='2026-01-01T01:00:00Z'),policy(),'demo-region')
    assert result['rows'][0]['state']=='unavailable' and 'boundary' in result['rows'][0]['reason']
