Answer the spoken request about the selection in plain spoken sentences.

Request: Walk me through this in detail.

Selection:

To rotate the signing key: first generate a new key pair and upload the public half to the key registry. Then deploy the services with both the old and new public keys trusted. Once every service reports the new key as trusted, switch the signer to the new private key. Wait at least twenty four hours so tokens signed with the old key expire, then remove the old public key from every service and delete the old private key.
