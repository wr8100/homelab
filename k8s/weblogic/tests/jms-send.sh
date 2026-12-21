#!/usr/bin/env bash
# Wysyła wiadomości do jms/LabQueue: <liczba połączeń> x <wiadomości na połączenie>
set -euo pipefail
C=${1:-3}; N=${2:-10}; Q=${3:-jms/Zamowienia}
kubectl -n wls-lab get secret lab-wls-weblogic-credentials -o jsonpath='{.data.password}' | base64 -d | \
kubectl -n wls-lab exec -i lab-wls-admin-server -c weblogic-server -- bash -c "read -r P; cat > /tmp/send.py << EOF
from java.util import Hashtable
from javax.naming import Context, InitialContext
from javax.jms import Session, DeliveryMode
import time
env = Hashtable()
env.put(Context.INITIAL_CONTEXT_FACTORY, 'weblogic.jndi.WLInitialContextFactory')
env.put(Context.PROVIDER_URL, 't3://lab-wls-cluster-cluster-1:8001')
env.put(Context.SECURITY_PRINCIPAL, 'weblogic')
env.put(Context.SECURITY_CREDENTIALS, '\$P')
ctx = InitialContext(env)
cf = ctx.lookup('jms/LabCF'); q = ctx.lookup('$Q')
stamp = int(time.time())
for c in range($C):
    conn = cf.createConnection()
    s = conn.createSession(False, Session.AUTO_ACKNOWLEDGE)
    p = s.createProducer(q); p.setDeliveryMode(DeliveryMode.PERSISTENT)
    for i in range($N):
        p.send(s.createTextMessage('zamowienie-%d-%d-%d' % (stamp, c, i)))
    conn.close()
print 'WYSLANO do $Q: %d trwalych wiadomosci' % ($C * $N)
ctx.close()
EOF
/u01/oracle/oracle_common/common/bin/wlst.sh /tmp/send.py 2>&1 | grep -E 'WYSLANO|Error|Exception'; rm -f /tmp/send.py"
