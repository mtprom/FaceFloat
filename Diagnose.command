#!/bin/bash
cd "$(dirname "$0")"
swift scripts/diag.swift diag.txt
echo "Saved diag.txt. You can close this window."
