# Airflow image plus the libraries the pipeline scripts use.
# apache-airflow is pinned to the image's own version so pip never upgrades it.
FROM apache/airflow:3.4.1
RUN pip install --no-cache-dir "apache-airflow==${AIRFLOW_VERSION}" "psycopg[binary]" python-dotenv
