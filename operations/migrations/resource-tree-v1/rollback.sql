begin;
set local lock_timeout='3s';
drop function api.bifurcate_resource_tree();
notify pgrst,'reload schema';
commit;
