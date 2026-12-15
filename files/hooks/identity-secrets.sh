write_secret upsert athenz identityprovider-jwt Opaque --rawfile identitydocument.jwt /generated/identitydocument.jwt
awk 'NF {print}' /generated/tls.crt > chain.pem
cat /ca/ca.cert.pem >> chain.pem
write_secret upsert athenz identityprovider-tls kubernetes.io/tls --rawfile tls.key /generated/tls.key --rawfile tls.crt chain.pem
