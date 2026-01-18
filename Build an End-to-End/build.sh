#!/bin/bash

# 1. Konfigurasi Variabel Input
echo "Silakan masukkan data yang diperlukan:"
read -p "Masukkan REGION (contoh: us-central1): " REGION
read -p "Masukkan PROCESSOR_ID dari Document AI: " PROCESSOR_ID
read -p "Masukkan API_KEY Geocoding: " API_KEY

export PROJECT_ID=$(gcloud config get-value core/project)
export BUCKET_LOCATION="us" # Berdasarkan instruksi bq location [cite: 132]
export CLOUD_FUNCTION_LOCATION=$REGION

echo "Memulai setup untuk Project: $PROJECT_ID di Region: $REGION..."

# 2. Mengaktifkan API [cite: 79-83]
gcloud services enable documentai.googleapis.com \
  cloudfunctions.googleapis.com \
  cloudbuild.googleapis.com \
  geocoding-backend.googleapis.com

# 3. Download Source Code [cite: 100-104]
mkdir -p ./documentai-pipeline-demo
gcloud storage cp -r gs://spls/gsp927/documentai-pipeline-demo/* ~/documentai-pipeline-demo/

# 4. Membuat Cloud Storage Buckets [cite: 122-127]
gsutil mb -c standard -l ${BUCKET_LOCATION} -b on gs://${PROJECT_ID}-input-invoices
gsutil mb -c standard -l ${BUCKET_LOCATION} -b on gs://${PROJECT_ID}-output-invoices
gsutil mb -c standard -l ${BUCKET_LOCATION} -b on gs://${PROJECT_ID}-archived-invoices

# 5. Membuat BigQuery Dataset dan Tables [cite: 132-141]
bq --location="US" mk -d --description "Form Parser Results" ${PROJECT_ID}:invoice_parser_results
cd ~/documentai-pipeline-demo/scripts/table-schema/
bq mk --table invoice_parser_results.doc_ai_extracted_entities doc_ai_extracted_entities.json
bq mk --table invoice_parser_results.geocode_details geocode_details.json

# 6. Membuat Pub/Sub Topic [cite: 147-149]
export GEO_CODE_REQUEST_PUBSUB_TOPIC=geocode_request
gcloud pubsub topics create ${GEO_CODE_REQUEST_PUBSUB_TOPIC}

# 7. Konfigurasi IAM Permissions [cite: 191-202]
PROJECT_NUMBER=$(gcloud projects describe $PROJECT_ID --format="value(projectNumber)")
gcloud iam service-accounts create "service-$PROJECT_NUMBER" --display-name "Cloud Storage Service Account" || true
gcloud projects add-iam-policy-binding $PROJECT_ID \
  --member="serviceAccount:service-$PROJECT_NUMBER@gs-project-accounts.iam.gserviceaccount.com" \
  --role="roles/pubsub.publisher"
gcloud projects add-iam-policy-binding $PROJECT_ID \
  --member="serviceAccount:service-$PROJECT_NUMBER@gs-project-accounts.iam.gserviceaccount.com" \
  --role="roles/iam.serviceAccountTokenCreator"

# 8. Deploy Cloud Run Functions [cite: 205-232]
cd ~/documentai-pipeline-demo/scripts

# Fungsi 1: Process Invoices
# Catat: Variabel lingkungan diatur langsung saat deploy untuk efisiensi [cite: 244-247]
gcloud functions deploy process-invoices \
  --no-gen2 \
  --region=${CLOUD_FUNCTION_LOCATION} \
  --entry-point=process_invoice \
  --runtime=python39 \
  --source=cloud-functions/process-invoices \
  --timeout=400 \
  --set-env-vars GCP_PROJECT=${PROJECT_ID},PROCESSOR_ID=${PROCESSOR_ID},PARSER_LOCATION=us,GCS_OUTPUT_URI_PREFIX=processed,TIMEOUT=300,GEOCODE_REQUEST_TOPICNAME=${GEO_CODE_REQUEST_PUBSUB_TOPIC} \
  --trigger-resource=gs://${PROJECT_ID}-input-invoices \
  --trigger-event=google.storage.object.finalize

# Fungsi 2: Geocode Addresses [cite: 256-257]
gcloud functions deploy geocode-addresses \
  --no-gen2 \
  --region=${CLOUD_FUNCTION_LOCATION} \
  --entry-point=process_address \
  --runtime=python39 \
  --source=cloud-functions/geocode-addresses \
  --timeout=60 \
  --set-env-vars API_key=${API_KEY} \
  --trigger-topic=${GEO_CODE_REQUEST_PUBSUB_TOPIC}

# 9. Menjalankan Tes 
echo "Mengunggah file sampel untuk pengujian..."
gsutil cp gs://spls/gsp927/documentai-pipeline-demo/sample-files/* gs://${PROJECT_ID}-input-invoices/

echo "Setup Selesai! Silakan cek log di Console atau periksa tabel BigQuery Anda."