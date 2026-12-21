#!/usr/bin/env bash
# Odbiera wszystkie wiadomości z jms/LabQueue, łącząc się z każdym managed serverem po kolei
set -euo pipefail
Q=${1:-jms/Zamowienia}
kubectl -n wls-lab get secret lab-wls-weblogic-credentials -o jsonpath='{.data.password}' | base64 -d | \
kubectl -n wls-lab exec -i lab-wls-admin-server -c weblogic-server -- bash -c "read -r P; cat > /tmp/recv.py << EOF
from java.util import Hashtable
from javax.naming import Context, InitialContext
from javax.jms import Session
total = 0
for srv in ['lab-wls-managed-server1', 'lab-wls-managed-server2', 'lab-wls-managed-server3']:
    env = Hashtable()
    env.put(Context.INITIAL_CONTEXT_FACTORY, 'weblogic.jndi.WLInitialContextFactory')
    env.put(Context.PROVIDER_URL, 't3://%s:8001' % srv)
    env.put(Context.SECURITY_PRINCIPAL, 'weblogic')
    env.put(Context.SECURITY_CREDENTIALS, '\$P')
    ctx = InitialContext(env)
    conn = ctx.lookup('jms/LabCF').createConnection()
    s = conn.createSession(False, Session.AUTO_ACKNOWLEDGE)
    r = s.createConsumer(ctx.lookup('$Q'))
    conn.start()
    n = 0
    m = r.receive(3000)
    while m is not None:
        n += 1
        m = r.receive(3000)
    conn.close(); ctx.close()
    print 'ODEBRANO: %s %d' % (srv, n)
    total += n
print 'ODEBRANO RAZEM: %d' % total
EOF
/u01/oracle/oracle_common/common/bin/wlst.sh /tmp/recv.py 2>&1 | grep -E 'ODEBRANO|Error|Exception'; rm -f /tmp/recv.py"
