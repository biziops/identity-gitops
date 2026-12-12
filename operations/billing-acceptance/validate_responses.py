"""Validate private native response samples against the locked OpenAPI contract."""
import argparse
import json
from pathlib import Path
import warnings
from jsonschema import Draft202012Validator,FormatChecker,ValidationError
with warnings.catch_warnings():
    warnings.simplefilter('ignore',DeprecationWarning)
    from jsonschema import RefResolver


def validate(schema_path,samples_path):
    doc=json.loads(schema_path.read_text());report=json.loads(samples_path.read_text());operations=set();count=0
    for sample in report['responses']:
        actual=sample['path'].strip('/').split('/');matches=[]
        for path,item in doc['paths'].items():
            template=path.strip('/').split('/')
            if len(actual)==len(template) and all(t.startswith('{') and t.endswith('}') or t==a for t,a in zip(template,actual)):
                if sample['method'].lower() in item:matches.append(item[sample['method'].lower()])
        if len(matches)!=1:raise ValueError('response has no unique declared operation')
        operation=matches[0];response=operation['responses'].get(str(sample['status']))
        if response is None:raise ValueError('undeclared response status for '+operation['operationId'])
        schema=response['content']['application/json']['schema']
        try:
            Draft202012Validator(schema,resolver=RefResolver.from_schema(doc),format_checker=FormatChecker()).validate(sample['body'])
        except ValidationError as error:
            raise ValueError('response schema mismatch: '+operation['operationId']+' /'+ '/'.join(map(str,error.absolute_path))) from None
        operations.add(operation['operationId']);count+=1
    return {'validated_responses':count,'declared_operations_observed':len(operations),'private_payloads_published':False}


if __name__=='__main__':
    p=argparse.ArgumentParser();p.add_argument('--schema',type=Path,required=True);p.add_argument('--samples',type=Path,required=True)
    args=p.parse_args();print(json.dumps(validate(args.schema,args.samples)))
