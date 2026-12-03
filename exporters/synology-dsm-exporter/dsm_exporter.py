import time

import requests
from prometheus_client import Gauge, start_http_server

SNMP_URL = "http://localhost:9116/snmp?target=homenas&auth=public_v2&module=synology"

# Recover current version from SMTP:
def get_current_dsm_version():
    try:
        response = requests.get(SNMP_URL)
        response.raise_for_status()

        # Process data:
        data = response.text

        for line in data.splitlines():
            if line.startswith("version"):
                encoded_version = line.split('version="')[1].split('"}')[0]
                if encoded_version:
                    return decode_dsm_version(encoded_version)
    except requests.HTTPError as e:
        print(f"Error fetching SNMP data: {e}")
        return None


# Function to decode the version
def decode_dsm_version(encoded_version):
    hex_string = encoded_version.replace("0x", "")
    decoded = bytes.fromhex(hex_string).decode("ascii")
    return decoded


# Update Prometheus metric:
def update_metric():
    decoded_version = get_current_dsm_version()
    if decoded_version:
        print(f"Decoded version: {decoded_version}")
        dsm_version_metric.labels(decoded_version=decoded_version).set(1)
    else:
        print("Failed to get decoded DSM version")

# Prometheus Gauge for the decoded DSM version
dsm_version_metric = Gauge("synology_dsm_version", "Decoded DSM Version", ["decoded_version"])

# Start Prometheus HTTP server
if __name__ == "__main__":
    # Start the HTTP server on port 8000
    start_http_server(8000)
    print("Starting DSM version exporter...")
    while True:
        update_metric()
        time.sleep(10)  # Keep the script running
