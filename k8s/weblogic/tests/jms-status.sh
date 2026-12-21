#!/usr/bin/env bash
# Stan JMS na serwerach WebLogic i liczba wierszy w tabelach JDBC Store
set -euo pipefail
kubectl -n wls-lab get secret lab-wls-weblogic-credentials -o jsonpath='{.data.password}' | base64 -d | \
kubectl -n wls-lab exec -i lab-wls-admin-server -c weblogic-server -- bash -c 'read -r P; cat > /tmp/st.py << EOF
connect("weblogic", "$P", "t3://lab-wls-admin-server:7001")
for sr in domainRuntimeService.getServerRuntimes():
    jr = sr.getJMSRuntime()
    if jr is None:
        continue
    for j in jr.getJMSServers():
        for d in j.getDestinations():
            print "JMS: %-16s %-35s zdrowie=%s msgs=%d pending=%d" % (sr.getName(), j.getName(), j.getHealthState().getState(), d.getMessagesCurrentCount(), d.getMessagesPendingCount())
disconnect()
EOF
/u01/oracle/oracle_common/common/bin/wlst.sh /tmp/st.py 2>&1 | grep -E "JMS:|Error|Exception"; rm -f /tmp/st.py'
kubectl -n db exec -i oracle-db-0 -- sqlplus -s / as sysdba << 'EOF'
SET FEEDBACK OFF
ALTER SESSION SET CONTAINER=FREEPDB1;
SET SERVEROUTPUT ON
DECLARE n NUMBER;
BEGIN
  FOR t IN (SELECT table_name FROM dba_tables WHERE owner = 'WLSJMS' ORDER BY 1) LOOP
    EXECUTE IMMEDIATE 'SELECT COUNT(*) FROM WLSJMS."' || t.table_name || '"' INTO n;
    DBMS_OUTPUT.PUT_LINE('DB:  ' || RPAD(t.table_name, 40) || 'wiersze=' || n);
  END LOOP;
END;
/
EXIT
EOF
