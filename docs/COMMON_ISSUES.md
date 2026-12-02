# Video thumbnails not working

If your Invidious instance is not configured correctly, Flickloft may not display thumbnails or play videos.

To check your instance, open the following URL in a browser:

```text
https://<your_instance_url>/api/v1/videos/SurUidVDQf4
```

Check that the `videoThumbnails` field contains full URLs, for example `https://<your_instance_url>/vi/SurUidVDQf4/maxres.jpg`, rather than paths beginning with `/`.

If the URLs are relative, check these Invidious settings:

```yaml
# The port you use to access Invidious in your browser (443 for HTTPS or 80 for HTTP unless you specify a different port).
external_port: 443
# The domain name or IP address you use to access your Invidious instance.
domain: mydomainname.com
```

# Can't subscribe to a channel, add a video to a playlist, or make similar changes

If you signed in to Flickloft using a token, your Invidious server may not have granted the necessary permissions. See [Invidious issue #4200](https://github.com/iv-org/invidious/issues/4200).

- Sign in to your Invidious instance in your browser before starting token sign-in in Flickloft.
- Alternatively, use the cookie sign-in method in Flickloft.

Adapted from the upstream Clipious wiki.
