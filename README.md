# Command Workshop

Command Workshop (formerly OnMyCommand, or OMC) is an engine to execute command line tools and shell scripts - but not by typing in some command line interface - the idea is to create GUI access points to the rich underlying Unix foundation of macOS.  

**[See how Command Workshop works - an interactive presentation](https://abracode.com/Projects/CommandWorkshop/)**

<a href="https://abracode.com/Projects/CommandWorkshop/">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://abracode.com/Projects/CommandWorkshop/images/poster-dark.png">
    <img src="https://abracode.com/Projects/CommandWorkshop/images/poster-light.png" alt="Command Workshop at a glance">
  </picture>
</a>

Most of the Command Workshop development effort nowadays is directed towards **building apps** based on Command.framework (Abracode.framework before 6.0) and CommandApplet.app (OMCApplet.app before 6.0).  
In contemporary terms you could describe Command Workshop as low code or no code macOS app development environment.  
One exemple of Command Workshop app is [AppletBuilder](https://github.com/abra-code/OMC/tree/master/Distribution/AppletBuilder.app) itself in version 5 distribution. Other apps:  

[Cadabra](https://github.com/abra-code/Cadabra)  
[ICEdit](https://github.com/abra-code/ICEditApp)  
[TextUtil](https://github.com/abra-code/TextUtilApp)  
[DocToDoc](https://github.com/abra-code/DocToDocApp)  
[Sips](https://github.com/abra-code/SipsApp)  
[Enoch](https://github.com/abra-code/EnochApp)  
[Find](https://github.com/abra-code/FindApp)  
[Delta](https://github.com/abra-code/DeltaApp)  
[Xattr](https://github.com/abra-code/XattrApp)  
[Watchdog](https://github.com/abra-code/WatchdogApp)  

Command Workshop has been available for macOS for over 15 years. Some historical information and legacy documentation is available [here](http://www.abracode.com/free/cmworkshop/on_my_command.html).  
Command Workshop started life as a **contextual menu plug-in** allowing users to add menu items to execute custom mini scripts by editing the preference plist. This functionality is still available but as Apple made classic in-proc contextual menu plug-ins obsolete, the usage has decreased. With recent macOS versions you need to use a special host app to load CM plug-ins. For more information see [Abracode Shortcuts.app](https://github.com/abra-code/Shortcuts)

## Key Design Ideas
### (Basic concepts under 5 minutes)

### **UI Entry Points**
The Command Engine handles the UI entry points. It could be a contextual menu item, could be an app start, a menu item in your applet, could be a button in a dialog. You provide a handler script (or command, if you will), which will be called by the engine when user initiates some action. Commands have assigned IDs (just unique strings) and you make the connection between UI element and the handler by command ID. A control in an ActionUI JSON window names it as its `actionID`, and a menu item in `MainMenu.json` the same way. That way a click on button can invoke an action in your script and say `echo "Hello World"`.

### **Environment Variables**
When your command handler is executed, the engine provides the relevant context information as environment variables, which your script can access and act upon.

It started with "touch" tool in the first revision of OnMyCommandCM contextual menu plug-in. How can we invoke the tool "touch" on selected file to bump its modification date?  
Well, the engine is providing the context information, in this case a path to the selected file:  
`touch "$OMC_OBJ_PATH"`

Similar with selected or clipboard text:  
`echo "$OMC_OBJ_TEXT"`

The same context information is available in applets, for example `$OMC_OBJ_PATH` holds the path for a file dropped on the app.

Applets show windows described in ActionUI JSON, and your command handler can access control values from the parent window with:  
`$OMC_ACTIONUI_VIEW_N_VALUE`  
or, for a table:  
`$OMC_ACTIONUI_TABLE_NNN_COLUMN_MMM_VALUE`  
(Nib-based windows, the older way, were removed in 6.0.)

Several other contextual or static environment variables are exported by the engine and the easiest way to find out what is available is to list them all in your script with:  
`env | grep "OMC" | sort`

### **Out Of Process**
The Command Engine runs your handler scripts in separate child processes. This has several implications:
- you cannot crash the host app - the stability of parent process is unaffected even by misbehaving code,
- the execution is mostly asynchronous (depends on execution mode if you are curious to look into details),
- since it is an out of process execution, the communication back to the host app from your script must be handled in special way. The Command Engine provides two command line tools to facilitate that: `omc_dialog_control` and `omc_next_command`,
- communication with other commands within the same app is limited but information can be shared through files or via private pasteboard. The Command Engine provides a `pasteboard` tool to help with this.


## Documentation
Ready to learn more? Start here:  

[Command Workshop Command Reference](Documentation/omc_command_reference.md)
\
[Command Workshop Runtime Context Reference](Documentation/omc_runtime_context_reference.md)
\
[Command Workshop Services Reference](Documentation/omc_services_reference.md)
\
[Building Command Workshop Applets](Documentation/building_omc_applet.md)

