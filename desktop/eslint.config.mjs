import globals from 'globals';
export default [
 {ignores:['node_modules/**','dist/**','output/**']},
 {files:['src/**/*.{js,jsx}','electron/**/*.cjs','scripts/**/*.cjs','tests/**/*.cjs','*.mjs'],languageOptions:{ecmaVersion:'latest',parserOptions:{ecmaFeatures:{jsx:true}},globals:{...globals.browser,...globals.node,__BUILD_ID__:'readonly'}},rules:{'no-undef':'error','no-unreachable':'error','no-constant-binary-expression':'error'}}
];
