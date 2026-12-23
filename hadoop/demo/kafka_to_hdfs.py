"""Zamówienia z Kafki do HDFS (Spark Structured Streaming, Kerberos).

Czyta temat od miejsca zapisanego w punkcie kontrolnym, zapisuje Parquet i kończy pracę.
Punkt kontrolny i zapis plików w HDFS dają razem exactly-once: ponowne uruchomienie
nie powiela danych.

Użycie: kafka_to_hdfs.py <broker:port> <temat> <katalog w HDFS> <principal> <keytab>
"""
import sys

from pyspark.sql import SparkSession
from pyspark.sql.functions import col, split

broker, topic, target, principal, keytab = sys.argv[1:6]
jaas = (
    "com.sun.security.auth.module.Krb5LoginModule required useKeyTab=true storeKey=true "
    f'keyTab="./{keytab}" principal="{principal}" serviceName="kafka";'
)

spark = SparkSession.builder.appName(f"{topic} -> HDFS").getOrCreate()

raw = (
    spark.readStream.format("kafka")
    .option("kafka.bootstrap.servers", broker)
    .option("kafka.security.protocol", "SASL_PLAINTEXT")
    .option("kafka.sasl.jaas.config", jaas)
    .option("subscribe", topic)
    .option("startingOffsets", "earliest")
    .load()
)

fields = split(col("value").cast("string"), ",")
orders = raw.select(
    fields[0].cast("long").alias("id"),
    fields[1].alias("klient"),
    fields[2].alias("region"),
    fields[3].cast("int").alias("kwota"),
    col("timestamp").alias("czas"),
)

query = (
    orders.writeStream.format("parquet")
    .partitionBy("region")
    .option("path", f"{target}/dane")
    .option("checkpointLocation", f"{target}/checkpoint")
    .trigger(availableNow=True)
    .start()
)
query.awaitTermination()

result = spark.read.parquet(f"{target}/dane")
print("WIERSZE W HDFS:", result.count())
result.groupBy("region").sum("kwota").orderBy("region").show()
