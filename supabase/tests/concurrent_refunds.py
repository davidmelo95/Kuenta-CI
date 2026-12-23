# Isolated PostgreSQL CI only. Genuine separate psql sessions, no network provider.
# The lock wait is observed in pg_stat_activity before releasing the winner.
import json
import os
import subprocess
import time

A = "aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa"
B = "bbbbbbbb-2222-4222-8222-bbbbbbbbbbbb"
POST = "public.post_commercial_refund(uuid,uuid,uuid,uuid,text,date,jsonb)"
ACCESS = "public.change_workspace_member_access(uuid,uuid,bigint,text,text)"
CORE = "public.apply_ledger_command(uuid,uuid,text,date,text,jsonb,uuid,text,uuid,bigint)"
COMMAND = ["psql", "-X", "-qAt", "-v", "ON_ERROR_STOP=1"]

def env(name):
    return dict(os.environ, PGAPPNAME=name, PGOPTIONS="-c statement_timeout=20000 -c lock_timeout=15000")

def query(sql, name="kuenta-concurrency-control"):
    result = subprocess.run(COMMAND + ["-c", sql], env=env(name), text=True,
                            capture_output=True, timeout=30)
    if result.returncode:
        raise RuntimeError(result.stderr + result.stdout)
    return result.stdout.strip()

def actor(user):
    return f"SET ROLE authenticated; SET request.jwt.claim.sub='{user}';"

def expect(condition, message):
    if not condition:
        raise AssertionError(message)

def pair(first_sql, second_sql, name):
    winner = subprocess.Popen(COMMAND, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT, text=True, env=env(name+"-winner"))
    waiter = None
    try:
        winner.stdin.write("BEGIN;\n"+first_sql+"\nSELECT 'winner-ready';\n")
        winner.stdin.flush()
        first_lines = []
        while True:
            line = winner.stdout.readline()
            if not line:
                raise RuntimeError("Winner failed: "+"".join(first_lines))
            if line.strip() == "winner-ready":
                break
            first_lines.append(line)
        waiter = subprocess.Popen(COMMAND + ["-c", second_sql], stdout=subprocess.PIPE,
                                  stderr=subprocess.PIPE, text=True, env=env(name+"-waiter"))
        deadline = time.monotonic()+8
        while time.monotonic()<deadline:
            if waiter.poll() is not None:
                out, err = waiter.communicate()
                raise AssertionError("Waiter exited before lock contention: "+out+err)
            if query(f"SELECT EXISTS(SELECT 1 FROM pg_stat_activity WHERE application_name='{name}-waiter' AND wait_event_type='Lock');") == "t":
                break
            time.sleep(0.08)
        else:
            raise AssertionError("No actual lock contention observed")
        winner.stdin.write("COMMIT;\n\\q\n")
        winner.stdin.flush()
        winner.stdin.close()
        winner.wait(timeout=25)
        expect(winner.returncode==0, "Winner commit failed: "+winner.stdout.read())
        out, err = waiter.communicate(timeout=25)
        return "".join(first_lines).strip(), waiter.returncode, out.strip(), err
    finally:
        for proc in (waiter,winner):
            if proc is not None and proc.poll() is None:
                proc.kill()
                proc.wait(timeout=5)

# Fixture lives only in disposable CI database. No fixture grant survives script.
expect(query(f"SELECT NOT has_function_privilege('authenticated','{POST}','EXECUTE') AND NOT has_function_privilege('authenticated','{ACCESS}','EXECUTE') AND NOT has_function_privilege('authenticated','{CORE}','EXECUTE');")=="t","Unreviewed RPC exposed")
try:
    ctx = json.loads(query(f"""
    INSERT INTO auth.users(id,email) VALUES('{A}','race-a@kuenta.test'),('{B}','race-b@kuenta.test');
    SET request.jwt.claim.sub='{A}';
    CREATE TEMP TABLE race_ctx(ws uuid,bank uuid,expense uuid,purchases uuid[]);
    INSERT INTO race_ctx(ws) SELECT public.create_workspace_with_owner('Race fixture','familiar');
    INSERT INTO public.workspace_members(workspace_id,user_id,role) SELECT ws,'{B}','owner' FROM race_ctx;
    WITH ins AS (INSERT INTO public.accounts(workspace_id,name,kind,last4) SELECT ws,'Banco','debito','1234' FROM race_ctx RETURNING id)
    UPDATE race_ctx SET bank=(SELECT id FROM ins);
    UPDATE race_ctx c SET expense=(SELECT id FROM public.accounts WHERE workspace_id=c.ws AND kind='gasto');
    DO $$
    DECLARE c race_ctx%ROWTYPE; ids uuid[]:=ARRAY[]::uuid[]; reply jsonb;
    BEGIN
      SELECT * INTO c FROM race_ctx;
      FOR n IN 1..3 LOOP
        reply:=public.apply_ledger_command(c.ws,gen_random_uuid(),'expense','2026-01-01','Compra',
         jsonb_build_array(jsonb_build_object('account_id',c.expense,'signed_cents','120000','currency','MXN'),
         jsonb_build_object('account_id',c.bank,'signed_cents','-120000','currency','MXN')));
        ids:=array_append(ids,(reply->>'entry_id')::uuid);
      END LOOP;
      UPDATE race_ctx SET purchases=ids;
      BEGIN
        UPDATE public.accounts SET currency='USD' WHERE workspace_id=c.ws AND id=c.bank;
        RAISE EXCEPTION 'Currency rewrite accepted';
      EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Identidad contable de cuenta inmutable.' THEN RAISE; END IF; END;
      BEGIN
        UPDATE public.accounts SET kind='gasto' WHERE workspace_id=c.ws AND id=c.bank;
        RAISE EXCEPTION 'Kind rewrite accepted';
      EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Identidad contable de cuenta inmutable.' THEN RAISE; END IF; END;
      BEGIN
        UPDATE public.accounts SET last4='1234567890123456' WHERE workspace_id=c.ws AND id=c.bank;
        RAISE EXCEPTION 'Long card number accepted';
      EXCEPTION WHEN check_violation THEN NULL; END;
      UPDATE public.accounts SET name='Banco renombrado' WHERE workspace_id=c.ws AND id=c.bank;
    END $$;
    GRANT EXECUTE ON FUNCTION {POST},{ACCESS} TO authenticated;
    SELECT row_to_json(race_ctx) FROM race_ctx;
    """))
    ws, bank, purchases = ctx["ws"],ctx["bank"],ctx["purchases"]
    def refund(user, op, purchase, amount):
        return actor(user)+f" SELECT public.post_commercial_refund('{ws}','{op}','{purchase}','{bank}','{amount}','2026-01-02','[]');"
    op1="11111111-1111-4111-8111-111111111111"
    first, rc, out, err = pair(refund(A,op1,purchases[0],30000),refund(A,op1,purchases[0],30000),"kuenta-replay")
    expect(rc==0,err)
    left,right=json.loads(first),json.loads(out)
    expect(left["idempotent"] is False and right["idempotent"] is True and left["entry_id"]==right["entry_id"],"Concurrent replay duplicated")
    print("PASS NUBE-01-L concurrent exact replay")
    first, rc, out, err = pair(
        refund(A,"22222222-2222-4222-8222-222222222222",purchases[1],80000),
        refund(B,"33333333-3333-4333-8333-333333333333",purchases[1],80000),"kuenta-cap")
    expect(rc!=0 and "Devolución excede compra." in err,"Competing refund exceeded original: "+out+err)
    print("PASS NUBE-01-L competing refunds respect cap")
    first, rc, out, err = pair(
        actor(A)+f" SELECT public.change_workspace_member_access('{ws}','{B}',1,'owner','revoked');",
        refund(B,"44444444-4444-4444-8444-444444444444",purchases[2],10000),"kuenta-revoke")
    expect(rc!=0 and "Devolución no autorizada." in err,"Revoked member posted after lock: "+out+err)
    expect(json.loads(first)["status"]=="revoked","Revocation failed")
    print("PASS NUBE-01-L revocation wins against waiting refund")
    summary=json.loads(query(f"""
      SELECT json_build_object(
       'entries',(SELECT count(*) FROM public.journal_entries WHERE workspace_id='{ws}'),
       'ops',(SELECT count(*) FROM public.sync_operations WHERE workspace_id='{ws}'),
       'refunds',(SELECT count(*) FROM public.commercial_refund_links WHERE workspace_id='{ws}'),
       'receipts',(SELECT count(*) FROM public.atomic_refund_commands WHERE workspace_id='{ws}'),
       'net',(SELECT sum(signed_cents) FROM public.journal_lines WHERE workspace_id='{ws}' AND account_id='{ctx["expense"]}'),
       'direct_write',has_table_privilege('authenticated','public.accounts','UPDATE')
      );
    """))
    expect(summary==dict(entries=5,ops=5,refunds=2,receipts=2,net=250000,direct_write=False),f"Unexpected final ledger {summary}")
    print("PASS NUBE-01-L account identity, last4, five postings, two refunds and exact net")
finally:
    query(f"REVOKE EXECUTE ON FUNCTION {POST},{ACCESS} FROM authenticated;")
    expect(query(f"SELECT NOT has_function_privilege('authenticated','{POST}','EXECUTE') AND NOT has_function_privilege('authenticated','{ACCESS}','EXECUTE');")=="t","Temporary grants persisted")
