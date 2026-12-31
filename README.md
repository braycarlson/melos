# melos

<p align="center">
    <em>A library for real-time vocal processing in Zig.</em>
</p>

<p align="center">
    <a href="build.zig.zon"><img alt="zig" src="https://img.shields.io/badge/zig-0.17.1%2B-blue.svg?style=flat-square"></a>
    <a href="LICENSE"><img alt="license" src="https://img.shields.io/badge/license-MIT-blue.svg?style=flat-square"></a>
</p>

<p align="center">
    <a href="docs/usage.md"><strong>Documentation</strong></a>
</p>

<br>

melos detects the pitch of a monophonic voice and corrects it to a key and scale. It can also add harmony voices, a choir, a vocoder and other effects. The library processes frames of 480 samples at 48 kHz and does not allocate memory.
