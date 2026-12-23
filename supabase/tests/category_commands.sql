BEGIN;
INSERT INTO auth.users(id,email) VALUES('eeeeeeee-1111-4111-8111-eeeeeeeeeeee','category-a@kuenta.test'),('ffffffff-2222-4222-8222-ffffffffffff','category-b@kuenta.test');
SELECT set_config('request.jwt.claim.sub','eeeeeeee-1111-4111-8111-eeeeeeeeeeee',true);
CREATE TEMP TABLE cat_ctx(w uuid,d uuid,root uuid,child uuid,entry uuid);
GRANT SELECT ON cat_ctx TO authenticated;
DO $$ DECLARE w uuid; d uuid; BEGIN
 w:=public.create_workspace_with_owner('Categorías','familiar');
 INSERT INTO public.user_devices(user_id,device_label,platform) VALUES(auth.uid(),'A','web') RETURNING id INTO d;
 INSERT INTO cat_ctx VALUES(w,d,gen_random_uuid(),gen_random_uuid(),gen_random_uuid());
END $$;
GRANT EXECUTE ON FUNCTION public.apply_category_command(jsonb) TO authenticated;
SET LOCAL ROLE authenticated;
DO $$ DECLARE x cat_ctx%ROWTYPE; c jsonb; child jsonb; arc jsonb; res jsonb; BEGIN
 SELECT * INTO x FROM cat_ctx;
 c:=jsonb_build_object('protocolVersion',1,'sourceSchemaVersion',32,'workspaceId',x.w,'deviceId',x.d,'opId',gen_random_uuid(),'baseVersion','0','createdAt','2026-12-01T12:00:00.000Z','type','create_category','payload',jsonb_build_object('categoryId',x.root,'name','Ferretería','flow','expense','parentCategoryId',NULL,'icon','tag','isAntExpense',false));
 res:=public.apply_category_command(c);
 IF res->>'version' IS DISTINCT FROM '1' OR res->>'idempotent' IS DISTINCT FROM 'false' THEN RAISE EXCEPTION 'Wrong create receipt'; END IF;
 IF public.apply_category_command(c)->>'idempotent' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'Retry failed'; END IF;
 child:=jsonb_set(jsonb_set(jsonb_set(jsonb_set(c,'{opId}',to_jsonb(gen_random_uuid())),'{payload,categoryId}',to_jsonb(x.child)),'{payload,parentCategoryId}',to_jsonb(x.root)),'{payload,name}','"Materiales"');
 PERFORM public.apply_category_command(child);
 BEGIN
  PERFORM public.apply_category_command(jsonb_set(jsonb_set(jsonb_set(c,'{opId}',to_jsonb(gen_random_uuid())),'{payload,categoryId}',to_jsonb(gen_random_uuid())),'{payload,name}','"FERRETERÍA"'));
  RAISE EXCEPTION 'Duplicate name accepted';
 EXCEPTION WHEN unique_violation THEN NULL; END;
 arc:=c||jsonb_build_object('type','set_category_archived','baseVersion','1','opId',gen_random_uuid(),'payload',jsonb_build_object('categoryId',x.root,'isArchived',true));
 BEGIN
  PERFORM public.apply_category_command(arc);
  RAISE EXCEPTION 'Active child orphaned';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Archiva primero las subcategorías activas.' THEN RAISE; END IF; END;
 PERFORM public.apply_category_command(jsonb_set(jsonb_set(arc,'{opId}',to_jsonb(gen_random_uuid())),'{payload,categoryId}',to_jsonb(x.child)));
 PERFORM public.apply_category_command(arc);
 BEGIN
  PERFORM public.apply_category_command(jsonb_set(jsonb_set(jsonb_set(jsonb_set(arc,'{opId}',to_jsonb(gen_random_uuid())),'{baseVersion}','"2"'),'{payload,categoryId}',to_jsonb(x.child)),'{payload,isArchived}','false'));
  RAISE EXCEPTION 'Child restored under archived parent';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Restaura primero las categorías superiores.' THEN RAISE; END IF; END;
 BEGIN
  PERFORM public.apply_category_command(jsonb_set(jsonb_set(arc,'{opId}',to_jsonb(gen_random_uuid())),'{payload,isArchived}','false'));
  RAISE EXCEPTION 'Stale version accepted';
 EXCEPTION WHEN serialization_failure THEN NULL; END;
 PERFORM set_config('request.jwt.claim.sub','ffffffff-2222-4222-8222-ffffffffffff',true);
 BEGIN
  PERFORM public.apply_category_command(c);
  RAISE EXCEPTION 'Foreign actor accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
SELECT set_config('request.jwt.claim.sub','eeeeeeee-1111-4111-8111-eeeeeeeeeeee',true);
DO $$ DECLARE x cat_ctx%ROWTYPE; BEGIN
 SELECT * INTO x FROM cat_ctx;
 IF (SELECT count(*) FROM public.categories WHERE workspace_id=x.w)<>2 OR (SELECT count(*) FROM public.category_command_receipts WHERE workspace_id=x.w)<>4
 OR (SELECT count(*) FROM public.categories WHERE workspace_id=x.w AND is_archived AND version=2)<>2
 OR NOT EXISTS(SELECT 1 FROM public.categories WHERE workspace_id=x.w AND id=x.child AND parent_category_id=x.root)
 OR EXISTS(SELECT 1 FROM public.journal_entries WHERE workspace_id=x.w) THEN RAISE EXCEPTION 'Category history or receipt mismatch'; END IF;
END $$;
ROLLBACK;
\echo PASS NUBE-02-B2: hierarchy, duplicate name, safe archive, stale version, retry, isolation and zero postings
