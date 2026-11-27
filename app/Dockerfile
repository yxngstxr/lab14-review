FROM python:3.12-slim
RUN pip install --no-cache-dir "psycopg[binary]==3.2.3"
RUN useradd --uid 10001 --create-home app
WORKDIR /app
COPY web.py writer.py /app/
USER app
EXPOSE 8000
CMD ["python", "-u", "web.py"]
