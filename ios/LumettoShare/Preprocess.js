// Runs in the Safari page being shared, to hand over its title, address and selected text.
var LumettoPreprocess = function () {};
LumettoPreprocess.prototype = {
    run: function (arguments) {
        arguments.completionFunction({
            title: document.title,
            url: document.URL,
            selection: String(window.getSelection())
        });
    }
};
var ExtensionPreprocessingJS = new LumettoPreprocess();
