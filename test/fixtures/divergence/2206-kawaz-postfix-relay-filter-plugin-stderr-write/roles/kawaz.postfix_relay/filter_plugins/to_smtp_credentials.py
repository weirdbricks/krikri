# -*- coding: utf-8 -*-
import base64
import hashlib
import hmac
import re
import sys

# The role's own plugin imports an invalid escape sequence (re.search with
# '\.'), which Python 3.12+ reports as a SyntaxWarning on the task's stderr -
# the write krikri dropped (issue #2206). That warning only fires on a
# bytecode-cache miss and its text carries this file's absolute path, so the
# case pins the same trigger with a write that repeats on every import and
# stays short enough for real's 256-character report to survive the scratch
# directory being normalized.
sys.stderr.write("kawaz.postfix_relay filter plugin import noise\n")


def to_smtp_credentials(_password, region=None, relayhost=None, password_conversion_mode=None, **kv):
    if password_conversion_mode == None or password_conversion_mode == "aws_ses_v4":
        return to_smtp_credentials_aws_ses_v4(_password, region, relayhost)
    if password_conversion_mode == "aws_ses_before20190110":
        return to_smtp_credentials_aws_ses_before20190110(_password)
    raise AnsibleFilterError('Invalid value for password_conversion_mode: %s' % password_conversion_mode)

def to_smtp_credentials_aws_ses_before20190110(password):
    return base64.b64encode(chr(2).encode() + hmac.new(password.encode("utf-8"), b"SendRawEmail", hashlib.sha256).digest()).decode()

def hmac_sha256(key, msg):
    return hmac.new(key, msg.encode('utf-8'), hashlib.sha256).digest()

def to_smtp_credentials_aws_ses_v4(password, region='us-east-1', relayhost=None):
    if relayhost != None:
        m = re.search(r'email-smtp\.([a-z0-9-]+)\.amazonaws.com', relayhost)
        if m != None:
            region = m.group(1)
    if region == None:
        region = 'us-east-1'
    signature = hmac_sha256(("AWS4" + password).encode('utf-8'), "11111111")
    signature = hmac_sha256(signature, region)
    signature = hmac_sha256(signature, "ses")
    signature = hmac_sha256(signature, "aws4_request")
    signature = hmac_sha256(signature, "SendRawEmail")
    signatureAndVersion = bytes([0x04]) + signature
    smtpPassword = base64.b64encode(signatureAndVersion)
    return smtpPassword.decode()

class FilterModule(object):
    def filters(self):
        return {
            'to_smtp_credentials': to_smtp_credentials
        }
