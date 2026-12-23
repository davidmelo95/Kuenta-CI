# Shared acceptance vectors, executed only on the disposable PostgreSQL CI DB.
# Hex transport avoids shell/SQL interpolation of JSON strings.
import json
import pathlib
import subprocess

path = pathlib.Path(__file__).parent / "fixtures" / "refund_wire_vectors.json"
vectors = json.loads(path.read_text(encoding="utf-8"))
sql = ["BEGIN;"]
for vector in vectors:
    name = vector["name"]
    assert name.isascii() and name.replace("_", "").isalnum()
    encoded = json.dumps(vector["command"], ensure_ascii=True, separators=(",", ":")).encode("utf-8").hex()
    expected = "true" if vector["accepted"] else "false"
    sql.append(f"""
DO $$
DECLARE accepted boolean:=true;
BEGIN
 BEGIN
  PERFORM public.validate_refund_envelope(convert_from(decode('{encoded}','hex'),'UTF8')::jsonb);
 EXCEPTION WHEN data_exception OR raise_exception THEN accepted:=false;
 END;
 IF accepted IS DISTINCT FROM {expected} THEN
  RAISE EXCEPTION 'Wire parity mismatch: {name}, accepted=%',accepted;
 END IF;
END $$;
""")
sql.append("ROLLBACK;")
result = subprocess.run(["psql","-X","-q","-v","ON_ERROR_STOP=1"],input="\n".join(sql),text=True,capture_output=True,timeout=60)
if result.returncode:
    raise RuntimeError(result.stderr+result.stdout)
print(f"PASS NUBE-02-A3: {len(vectors)} shared TypeScript/PostgreSQL validation vectors")
