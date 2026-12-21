# Most JMS -> Kafka (WLST/Jython). Gwarancja at-least-once:
# odbior z JMS -> wyslanie do Kafki i czekanie na potwierdzenie -> acknowledge w JMS.
import sys, time
from java.lang import System
from java.util import Properties, Hashtable
from javax.naming import Context, InitialContext
from javax.jms import Session
from org.apache.kafka.clients.producer import KafkaProducer, ProducerRecord

def env(n):
    v = System.getenv(n)
    if v is None:
        print('BRAK zmiennej ' + n); sys.exit(1)
    return v

USER, PWD = env('WLS_USER'), env('WLS_PASSWORD')
MEMBERS   = env('JMS_MEMBERS').split(',')   # jeden URL t3:// na kazdy managed server
QUEUE     = env('JMS_QUEUE')
CF        = env('JMS_CF')
TOPIC     = env('KAFKA_TOPIC')

def log(m):
    print(time.strftime('%H:%M:%S') + ' ' + m); sys.stdout.flush()

p = Properties()
p.put('bootstrap.servers', env('KAFKA_BOOTSTRAP'))
p.put('acks', 'all')                    # potwierdzenie po zapisie przez broker
p.put('enable.idempotence', 'true')     # bez duplikatow przy ponowieniach po stronie producenta
p.put('key.serializer',   'org.apache.kafka.common.serialization.StringSerializer')
p.put('value.serializer', 'org.apache.kafka.common.serialization.StringSerializer')
producer = KafkaProducer(p)
log('producent Kafki gotowy, temat ' + TOPIC)

def connect(url):
    h = Hashtable()
    h.put(Context.INITIAL_CONTEXT_FACTORY, 'weblogic.jndi.WLInitialContextFactory')
    h.put(Context.PROVIDER_URL, url)
    h.put(Context.SECURITY_PRINCIPAL, USER)
    h.put(Context.SECURITY_CREDENTIALS, PWD)
    ctx  = InitialContext(h)
    conn = ctx.lookup(CF).createConnection()
    sess = conn.createSession(False, Session.CLIENT_ACKNOWLEDGE)
    cons = sess.createConsumer(ctx.lookup(QUEUE))   # wiaze sie z lokalnym elementem UDQ
    conn.start()
    return {'ctx': ctx, 'conn': conn, 'cons': cons}

def close(l):
    for k in ('conn', 'ctx'):
        try: l[k].close()
        except: pass

links, total = {}, 0
while True:
    for url in MEMBERS:
        try:
            if url not in links:
                links[url] = connect(url)
                log('polaczono z ' + url)
            cons, n = links[url]['cons'], 0
            while n < 100:                      # max 100 naraz z jednego serwera, potem nastepny
                m = cons.receive(500)
                if m is None: break
                try:    body = m.getText()
                except: body = str(m)
                key  = m.getJMSMessageID()
                meta = producer.send(ProducerRecord(TOPIC, key, body)).get()   # czekamy na brokera
                m.acknowledge()                 # dopiero teraz JMS usuwa wiadomosc
                n += 1; total += 1
                log('%s -> partycja %d offset %d (razem %d)' % (url.split('//')[1].split(':')[0], meta.partition(), meta.offset(), total))
        except:
            log('BLAD na %s: %s; ponowie za chwile' % (url, sys.exc_info()[1]))
            if url in links: close(links.pop(url))
            time.sleep(5)
