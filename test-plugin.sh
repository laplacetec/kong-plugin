#!/bin/bash

# Test script for ai-anthropic-native plugin

set -e

KONG_PROXY="http://localhost:8000"
KONG_ADMIN="http://localhost:8001"

echo "=== Testing Kong AI Anthropic Native Plugin ==="

# Check if Kong is running
echo -e "\n1. Checking Kong status..."
curl -s "${KONG_ADMIN}/" | jq -r '.version'

# Check if plugin is loaded
echo -e "\n2. Checking if plugin is enabled..."
curl -s "${KONG_ADMIN}/plugins/enabled" | jq '.enabled_plugins | index("ai-anthropic-native")'

# Test Anthropic endpoint (non-streaming)
echo -e "\n3. Testing Anthropic endpoint (non-streaming)..."
curl -s "${KONG_PROXY}/v1/messages" \
  -H "Content-Type: application/json" \
  -H "anthropic-version: 2023-06-01" \
  -d '{
    "model": "claude-3-5-sonnet-20241022",
    "max_tokens": 100,
    "messages": [{"role": "user", "content": "Say hello in one word"}]
  }' | jq .

# Test streaming (shows raw SSE)
echo -e "\n4. Testing Anthropic streaming..."
curl -N "${KONG_PROXY}/v1/messages" \
  -H "Content-Type: application/json" \
  -H "anthropic-version: 2023-06-01" \
  -d '{
    "model": "claude-3-5-sonnet-20241022",
    "max_tokens": 100,
    "stream": true,
    "messages": [{"role": "user", "content": "Say hello in one word"}]
  }' 2>&1 | head -20

# Check cache headers
echo -e "\n5. Checking cache metric headers..."
curl -sI "${KONG_PROXY}/v1/messages" \
  -H "Content-Type: application/json" \
  -H "anthropic-version: 2023-06-01" \
  -d '{
    "model": "claude-3-5-sonnet-20241022",
    "max_tokens": 100,
    "messages": [{"role": "user", "content": "Hello"}]
  }' 2>&1 | grep -i "x-cache"

echo -e "\n=== Tests Complete ==="
