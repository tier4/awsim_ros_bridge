#!/usr/bin/bash
docker run -it --rm \
  -e BRIDGE_HOST=172.17.0.1 -e BRIDGE_PORT=7420 \
  -v $HOME/Downloads/AWSIM-Demo:/app/awsim \
  -v $(pwd)/config/topics.yaml:/app/config/topics.yaml:ro \
  aws_im:latest
