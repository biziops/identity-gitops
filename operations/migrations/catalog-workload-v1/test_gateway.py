import unittest
from unittest.mock import patch
import gateway as g


class Gateway(unittest.TestCase):
    body = {'toolRef': 'tool://demo/one', 'scopes':['test.read']}
    user = {'id': '00000000-0000-0000-0000-000000000001'}
    org = {'tenant_ref':'tenant','is_active':True}
    ref = {'binding_ref':'collaboration://'+'f'*32}

    def test_verified(self):
        result = {'scopes':['test.read'],'expiresIn':300,'accessToken':'short','secret':'hidden'}
        with patch.object(g, 'secret', side_effect=lambda k:k), patch.object(g,'call',side_effect=[
                self.user,[self.org],[self.ref],result]) as call:
            issued = g.request_grant('user',self.body)
            self.assertNotIn('secret', issued)
            self.assertEqual(issued['bindingRef'],self.ref['binding_ref'])
            self.assertEqual([c.args[0] for c in call.call_args_list],[g.USER,g.CONTEXTS,g.DISCOVER,g.ISSUE])
            self.assertEqual(call.call_args_list[2].args[1],dict(p_tenant='tenant',p_subject=self.user['id'],p_tool_ref='tool://demo/one'))
            self.assertEqual(call.call_args_list[3].args[1]['subjectToken'],'user')

    def test_denials(self):
        for stages in ([self.user,[]],[self.user,[self.org,self.org]],[self.user,[self.org],[]],
                       [self.user,[self.org],[self.ref,self.ref]],
                       [self.user,[self.org],[self.ref],{'scopes':['other']}]):
            with patch.object(g,'secret',return_value='test'),patch.object(g,'call',side_effect=stages):
                with self.assertRaises(PermissionError):
                    g.request_grant('user',self.body)
        with patch.object(g,'call') as call:
            for extra in ({'subject':'other'},{'tenant':'admin'},{'bindingRef':'no'},{'scopes':[]},{'scopes':['x','x']},
                          {'toolRef':'https://host'}):
                with self.assertRaises(ValueError):
                    g.request_grant('user',self.body|extra)
            call.assert_not_called()
