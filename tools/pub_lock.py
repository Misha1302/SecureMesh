"""Read the hosted records of the Pub-generated lock used by SecureMesh."""
import re


def hosted_packages(lock):
    text = lock.read_text()
    packages = {}
    for match in re.finditer(r'^  (\w+):\n(.*?)(?=^  \w+:|^sdks:|\Z)', text, re.M | re.S):
        name, fields = match.groups()
        if not re.search(r'^    source: hosted$', fields, re.M):
            continue
        version = re.search(r'^    version: "([^"/\\]+)"$', fields, re.M)
        digest = re.search(r'^      sha256: "?([0-9a-f]{64})"?$', fields, re.M)
        if (not version or not digest or name in packages
                or not re.search(r'^      url: "https://pub\.dev"$', fields, re.M)):
            raise ValueError(f'Unsupported hosted lock record: {name}')
        packages[name] = (version[1], digest[1])
    if not packages or len(packages) != len(re.findall(r'^    source: hosted$', text, re.M)):
        raise ValueError('Hosted lock records could not all be parsed')
    return packages
