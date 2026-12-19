# Keep the npm driver and the three bundled browser revisions in lockstep.
FROM mcr.microsoft.com/playwright:v1.50.1-noble
WORKDIR /opt/faber
RUN npm install --no-save --ignore-scripts --no-audit --no-fund playwright@1.50.1
USER pwuser
