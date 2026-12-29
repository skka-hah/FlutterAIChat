# React 小应用第三方依赖

编译页面离线加载 Babel。已发布的小应用只加载 React 与 React DOM。以下文件按 npm tarball 内原始字节保留，授权文本随文件归档。

| 包 | tarball 内的脚本 | 脚本 SHA-256 | 授权 |
| --- | --- | --- | --- |
| [`@babel/standalone@7.29.21`](https://registry.npmjs.org/@babel/standalone/-/standalone-7.29.21.tgz) | `package/babel.min.js` | `d3b11499d7ca53b34b456012c2d599395661e1bdfc36fdc15a5a84b551aa5828` | [MIT](LICENSE.babel.txt) |
| [`react@18.3.1`](https://registry.npmjs.org/react/-/react-18.3.1.tgz) | `package/umd/react.production.min.js` | `d949f1c3687aedadcedac85261865f29b17cd273997e7f6b2bfc53b2f9d4c4dd` | [MIT](LICENSE.react.txt) |
| [`react-dom@18.3.1`](https://registry.npmjs.org/react-dom/-/react-dom-18.3.1.tgz) | `package/umd/react-dom.production.min.js` | `35f4f974f4b2bcd44da73963347f8952e341f83909e4498227d4e26b98f66f0d` | [MIT](LICENSE.react-dom.txt) |

核对 tarball 时使用 npm 返回的 `dist.integrity`。Babel 的 `sourceMappingURL` 是上游文件中的调试标记，应用运行不依赖对应的映射文件。
