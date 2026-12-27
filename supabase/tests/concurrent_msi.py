# Isolated PostgreSQL CI only. Genuine separate psql sessions, no network provider.
# The lock wait is observed in pg_stat_activity before releasing the winner.
import json
import os
import subprocess
import time

A = "eeeeeeee-1111-4111-8111-eeeeeeeeeeee"
B = "ffffffff-2222-4222-8222-ffffffffffff"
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


# Only disposable CI; this suite is the last monetary test in the job.
from pathlib import Path
from copy import deepcopy
from uuid import uuid4
ROOT = Path(__file__).resolve().parent
PAY = "public.apply_msi_installment_payment(jsonb)"
ADJUST = "public.apply_msi_schedule_refund(jsonb)"
BDEV = "10000000-0000-4000-8000-000000000799"
def fixture(name):
    return json.loads((ROOT / "fixtures" / (name + ".json")).read_text(encoding="utf-8"))
def command(user, fn, payload):
    return actor(user) + " SELECT " + fn.split("(")[0] + "($test$" + json.dumps(payload, ensure_ascii=False) + "$test$::jsonb);"
def new_payment(source, user_device, version, number, amount, date):
    c = deepcopy(source)
    c.update(deviceId=user_device, opId=str(uuid4()), baseVersion=str(version))
    c["payload"]["installmentNumber"] = number
    p = c["payload"]["payment"]
    p.update(deviceId=user_device, opId=str(uuid4()))
    p["payload"].update(entryId=str(uuid4()), debitLineId=str(uuid4()), creditLineId=str(uuid4()), amountCents=str(amount), economicDate=date)
    return c
p = fixture("msi_installment_payment")
c = fixture("msi_schedule_refund")
ws = p["workspaceId"]
pid = p["payload"]["planId"]
expect(query(f"SELECT NOT has_function_privilege('authenticated','{PAY}','EXECUTE') AND NOT has_function_privilege('authenticated','{ADJUST}','EXECUTE');")=="t","Unreviewed RPC exposed")
try:
    setup = (ROOT / "msi_schedule_refund.sql").read_text(encoding="utf-8").split("GRANT EXECUTE ON FUNCTION public.apply_msi_installment_payment(jsonb)")[0]
    query(setup + f"""
      INSERT INTO public.workspace_members(workspace_id,user_id,role) VALUES('{ws}','{B}','owner');
      INSERT INTO public.user_devices(id,user_id,device_label,platform) VALUES('{BDEV}','{B}','B','web');
      GRANT EXECUTE ON FUNCTION {PAY},{ADJUST} TO authenticated;
      COMMIT;
    """)
    first, rc, out, err = pair(command(A,PAY,p),command(A,PAY,p),"msi-exact-replay")
    expect(rc==0,err)
    left,right=json.loads(first),json.loads(out)
    expect(left["idempotent"] is False and right["idempotent"] is True and left["entryId"]==right["entryId"],"Concurrent retry duplicated")
    print("PASS C2i exact concurrent retry")
    # A's reduction competes with B's independently identified payment of quota 2.
    # Both see plan version 2. A commits first; B must re-read and reject stale version.
    c["payload"]["changes"][1]["amountCents"]="2667"
    competing=new_payment(p,BDEV,2,2,3333,"2024-02-10")
    first,rc,out,err=pair(command(A,ADJUST,c),command(B,PAY,competing),"msi-refund-v-payment")
    expect(rc!=0 and "Versión MSI desactualizada." in err,"Stale competing payment accepted: "+out+err)
    expect(json.loads(first)["remainingCents"]=="2667","Unexpected reduced principal")
    print("PASS C2i two owners: reduction wins against waiting payment")
    # Both owners now attempt the surviving third quota. B wins; A may not pay twice.
    bpay=new_payment(p,BDEV,3,3,2667,"2024-02-10")
    apay=new_payment(p,p["deviceId"],3,3,2667,"2024-02-10")
    first,rc,out,err=pair(command(B,PAY,bpay),command(A,PAY,apay),"msi-competing-quota")
    expect(rc!=0 and "Versión MSI desactualizada." in err,"Competing quota accepted: "+out+err)
    expect(json.loads(first)["remainingCents"]=="0","Final quota not paid")
    summary=json.loads(query(f"""
      SELECT json_build_object(
       'entries',(SELECT count(*) FROM public.journal_entries WHERE workspace_id='{ws}'),
       'lines',(SELECT count(*) FROM public.journal_lines WHERE workspace_id='{ws}'),
       'payments',(SELECT count(*) FROM public.msi_installment_payment_receipts WHERE workspace_id='{ws}'),
       'reductions',(SELECT count(*) FROM public.msi_schedule_refund_receipts WHERE workspace_id='{ws}'),
       'plan_version',(SELECT version FROM public.installment_plans WHERE workspace_id='{ws}' AND id='{pid}'),
       'statuses',(SELECT array_agg(status ORDER BY installment_number) FROM public.installment_schedule WHERE workspace_id='{ws}' AND plan_id='{pid}'),
       'bank',(SELECT sum(signed_cents) FROM public.journal_lines WHERE workspace_id='{ws}' AND account_id='{p["payload"]["payment"]["payload"]["fromAccountId"]}'),
       'card',(SELECT sum(signed_cents) FROM public.journal_lines WHERE workspace_id='{ws}' AND account_id='{p["payload"]["payment"]["payload"]["toAccountId"]}'),
       'expense',(SELECT sum(signed_cents) FROM public.journal_lines l JOIN public.accounts a ON a.workspace_id=l.workspace_id AND a.id=l.account_id WHERE l.workspace_id='{ws}' AND a.kind='gasto'),
       'actor',(SELECT actor_user_id FROM public.msi_installment_payment_receipts WHERE workspace_id='{ws}' AND op_id='{bpay["opId"]}'),
       'balanced',NOT EXISTS(SELECT 1 FROM public.journal_lines WHERE workspace_id='{ws}' GROUP BY entry_id,currency HAVING sum(signed_cents)<>0)
      );
    """))
    expect(summary==dict(entries=4,lines=8,payments=2,reductions=1,plan_version=4,statuses=["pagada","cancelada","pagada"],bank=-6000,card=0,expense=6000,actor=B,balanced=True),f"Unexpected concurrent ledger {summary}")
    print("PASS C2i competing quota, exact final ledger and independent actor evidence")
finally:
    query(f"REVOKE EXECUTE ON FUNCTION {PAY},{ADJUST} FROM authenticated;")
    expect(query(f"SELECT NOT has_function_privilege('authenticated','{PAY}','EXECUTE') AND NOT has_function_privilege('authenticated','{ADJUST}','EXECUTE');")=="t","Temporary grants persisted")
