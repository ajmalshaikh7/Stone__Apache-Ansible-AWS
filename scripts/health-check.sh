#!/bin/bash
#Shebang - Tells Linux to run this file with Bash when it is run directly.

# Variables - The Apache page URL and the exact title we expect to find.
url='http://localhost/stone/'
expected_title='<title>STONE$ | Test automation</title>'


# HTTP status check - Print the status and stop with exit 2 if it isn't 200.
http_status=$(curl -sS -o /dev/null -w '%{http_code}' "$url")
echo "HTTP status $http_status"

if [[ "$http_status" != 200 ]]
then
    echo "FAIL (expected HTTP 200)"
    exit 2
fi


# Title check - Print PASS if the expected title is present or FAIL if it is missing.
if curl -sS "$url" | grep -F "$expected_title" > /dev/null
then
    echo "PASS"
    exit 0 
else
    echo "FAIL"
    exit 1
fi
